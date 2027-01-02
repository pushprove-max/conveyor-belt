#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# Engine cases: the buttons a belt row of the kept snapshot offers (acts) when its card has a line since the build
# (snapacts() and ACTSNOW, commands/snapshot.sh).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/snapboth.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/keptsnap.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/branch.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/testcards.sh"

# Unchanged live reads ran the correction again. A key sampled after it could
# also hide a retry written while the correction was running.
t_snapactscache() {
  setup '[]'
  keptline c20261101T000000-r-7 7 picked 2026-11-01T00:00:00Z
  echo '{"belt":[],"health":{}}' > "$ST/snapshot.live.json"
  fx_in '
    CONVEYOR_SNAPWHY=kept
    python3() {
      if [[ $* == *" pylib.snapshot.acts "* ]]; then
        echo run >> "$ST/calls"
        command python3 "$@" || return 1
        # The retry writer publishes after Python reads and before snapupdate saves.
        if [ ! -s "$RETRIED" ]; then cat "$STATE" > "$RETRIED" && touch -t 202601010000 "$RETRIED"; fi
      else command python3 "$@"; fi
    }
    live() ( . "$HERE/commands/snapshot.sh" snapshot --live )
    live && live && live || exit 1
    [ "$(wc -l < "$ST/calls")" -eq 2 ] || exit 2
    touch -t 202601010001 "$STATE"
    live || exit 3
    touch -t 202611020000 "$ST/snapshot.live.json"
    live || exit 4
    [ "$(wc -l < "$ST/calls")" -eq 4 ]'
  [ "$RC" = 0 ] && jq -es 'length == 5 and all(.health.pushFails == 0)' "$T/$CASE/run.out" >/dev/null ||
    fail "live correction missed reuse or invalidation ($RC): $(head -c 500 "$T/$CASE/run.out")"
}

# A kept snapshot predicted review from a build and ignored the lint that started next.
t_snapkeptlint() {
  local c=c20261101T000000-r-7 fixed=c20261101T000001-r-8 reviewed=c20261101T000002-r-9 now
  setup '[]'
  keptline "$c" 7 picked 2026-11-01T00:00:00Z
  keptline "$fixed" 8 picked 2026-11-01T00:00:01Z
  keptline "$reviewed" 9 picked 2026-11-01T00:00:02Z
  keptsnap "$(jq -cn --arg c "$c" --arg f "$fixed" --arg r "$reviewed" '
    {belt: [{card:$c, issue:7, step:"build"}, {card:$f, issue:8, step:"fix"}, {card:$r, issue:9, step:"review", review:1}]
      | map(.track = {at: (if .step == "review" then 1 else 0 end), steps: [{},{},{},{},{},{}]}
            | .track.steps[.track.at].state = "now")}')"
  now=$(utcat "$EPOCHSECONDS")
  # A reply check fix before review moved to Fix until the full snapshot put it back on Build.
  keptline "$c" 7 build "$now" '{"doneWhen":{"items":1,"met":0,"failed":["D1: missing evidence"]}}'
  keptline "$c" 7 start "$now" '{"of":"fix"}'
  keptread | jq -e '.belt[] | select(.issue == 7) | .step == "fix" and .track.at == 0 and
    .track.steps[0].state == "now" and .track.steps[0].replyFix == "now"' >/dev/null ||
    fail "reply check fix left Build"
  keptline "$c" 7 build "$now"
  keptline "$c" 7 start "$now" '{"of":"lint","before":"review"}'
  # A lint fix stays on Build. A review's fix since the snapshot moves the next lint to Fix.
  keptline "$fixed" 8 fix "$now"
  keptline "$fixed" 8 start "$now" '{"of":"lint","before":"review"}'
  keptline "$reviewed" 9 review "$now" '{"result":"NO-GO"}'
  keptline "$reviewed" 9 start "$now" '{"of":"fix"}'
  keptline "$reviewed" 9 fix "$now"
  keptline "$reviewed" 9 start "$now" '{"of":"lint","before":"review"}'
  keptread | jq -e '.belt | sort_by(.issue) | map([.step,.review,.track.label,.track.at,.track.steps[.track.at].state])
    == [["lint",null,"lint",0,"now"],["lint",null,"lint",0,"now"],["lint",null,"lint",2,"now"]]' >/dev/null ||
    fail "the kept snapshot misplaced lint after a build, a lint fix or a review fix"
}

# A live read waited on the full refresh instead of showing the new step during a summary build.
t_snapbusybuild() {
  local c=c20261101T000000-belt-7 now lk start s
  setup "$(jq -cs . <(issue 7 2026-11-01 P2))"
  keptline "$c" 7 picked 2026-11-01T00:00:00Z
  keptline "$c" 7 brief 2026-11-01T00:00:30Z
  loop snapshot --live --fresh | jq -e '.belt[0].step == "build"' >/dev/null || fail "no live build"
  exec {lk}>>"$ST/state.db.build.lock" && flock "$lk" || fail "no summary lock"
  start=$EPOCHSECONDS
  now=$(utcat "$start")
  keptline "$c" 7 test "$now" '{"result":"pass","before":"review"}'
  s=$(loop snapshot --live) && [ $((EPOCHSECONDS - start)) -lt 10 ] &&
    jq -e --arg t "$now" '.summaryBuilding and .belt[0].step == "review" and .belt[0].stepAt == $t' <<<"$s" >/dev/null ||
    fail "live snapshot missed review at $now during summary rebuild"
  # The feed lost its only refresh event when the summary lock was busy.
  CONVEYOR_SNAPREFRESH=1 CONVEYOR_SNAPWHY=records CONVEYOR_SNAPSTAGES="$ST/stages" loop snapshot --live &&
    [[ $(<"$ST/stages.owed") =~ ^[1-9][0-9]*$ ]] || fail "no delayed refresh after the summary lock"
  exec {lk}>&-
}

# A build after a change of only the summary rules stopped every new snapshot until it ended.
t_snapoldrules() {
  local a=c20261101T000000-belt-7 b=c20261101T000100-belt-8 me=$BASHPID lk
  setup "$(jq -cs . <(issue 7 2026-11-01 P2) <(issue 8 2026-11-01 P2))"
  keptline "$a" 7 picked 2026-11-01T00:00:00Z
  loop snapshot --live --fresh | jq -e '.belt[0].issue == 7' >/dev/null || fail "no live build"
  jq -cn --argjson p "$me" --arg t "$(p_started "$me")" --arg c "$(cd "$SRC" && pwd -P)" \
    '{pid: $p, started: $t, commit: ("b" * 40), checkout: $c}' > "$ST/loop.json"
  python3 -S - "$ST/state.db" <<'PY' || fail "could not date the summaries to older rules"
import sqlite3, sys
db = sqlite3.connect(sys.argv[1])
layout, rules, prices = db.execute("SELECT v FROM meta WHERE k='code'").fetchone()[0].split(":")
db.execute("UPDATE meta SET v=? WHERE k='code'", (f"{layout}:{int(rules) - 1}:{prices}",))
db.commit()
PY
  exec {lk}>>"$ST/state.db.build.lock" && flock "$lk" || fail "no summary lock"
  keptline "$b" 8 picked "$(utcat "$EPOCHSECONDS")"
  echo 1 > "$ST/snapshot.live.json.rest" || fail "could not expire the build rest"
  CONVEYOR_SNAPREFRESH=1 CONVEYOR_SNAPWHY=records loop snapshot --live 2>"$T/$CASE/err" || fail "refresh failed: $(cat "$T/$CASE/err")"
  jq -e '[.belt[].issue] | sort == [7, 8]' "$ST/snapshot.live.json" >/dev/null || fail "no new snapshot with #8 during the summary build"
  ! grep -h 'reading the original records' "$ST/snapshot.live.json.log" "$ST/snapshot.live.json.err" "$T/$CASE/err" || fail "the snapshot read all the original records"
  loop snapshot --live | jq -e '.summaryBuilding' >/dev/null || fail "the Board is not told of the summary build"
  exec {lk}>&-
}

# A snapshot between a Foreman retry and the next read mistook missing #7 below #9 for closed and erased its hold.
t_snapretryheld() {
  local f=$T/$CASE/feed out
  setup "[$(issue 7 2026-01-01),$(issue 9 2026-01-02 | jq -c '.body += "\n\nDepends on: #7"')]"
  mkdir -p "$f" && loop github "$f" && loop control hold 7 >/dev/null || fail "could not prepare the feed and hold #7"
  touch -t 202001010000 "$f/issues" "$ST/control.json" || fail "could not date the feed and hold before the read"
  fx_in 'asked >/dev/null && record c7 7 picked ok && record c7 7 blocked blocked'
  [ "$RC" = 0 ] || fail "could not save the list and block #7: $(cat "$T/$CASE/run.out")"
  CONVEYOR_RETRYBY=foreman loop retry 7 || fail "the Foreman could not retry #7"
  jq -e 'map(.number) == [9]' "$ST/issues.json" >/dev/null || fail "#7 did not leave the pick queue"
  # Reading the bare queue also made #9 look ready to samples and self-update during a GitHub wait.
  fx_in 'sample 0 4 running && stdb ask samples'
  jq -se 'last.queued == 0' "$T/$CASE/run.out" >/dev/null || fail "sample counted #9 ready while #7 was open"
  # shellcheck disable=SC2016 # expanded in the engine shell
  fx_in '. "$HERE/lib/selfupdateapply.sh" || exit 2
    ghwait() { return 0; }
    selfupdate_project_ready'
  [ "$RC" = 0 ] || fail "self-update lost the dependency on #7: $(cat "$T/$CASE/run.out")"
  out=$(CONVEYOR_GITHUB=$f loop snapshot --fresh) || fail "snapshot failed during retry"
  jq -e 'any(.open.held[]; .issue == 7)' <<<"$out" >/dev/null &&
    jq -e '.held | index(7) != null' "$ST/control.json" >/dev/null || fail "the snapshot lost the hold on #7"
}

# A past paid call after the brief must not replace the fix card's state between snapshot builds.
t_snappastcall() {
  local c=c20261117T100000-r-0 now
  setup '[]'
  keptpushfailure
  now=$(utcat "$EPOCHSECONDS")
  keptsnap '{"belt": [], "health": {"loop": true, "pushError": {"kind": "check", "check": "x", "sha": "aaaa", "fix": {"card": null, "state": "queued", "needsYou": false}}}}'
  keptline "$c" 0 picked "$now" '{"mainRed": "aaaa"}'
  keptline "$c" 0 brief "$now"
  keptline "$c" 0 hiddenauthor "$now" '{"usage":{"output":100}}'
  keptread | jq -e --arg c "$c" '.health.pushError.fix | .card == $c and .state == "brief"' >/dev/null ||
    fail "the fix card $c did not stay at brief after a past call"
}

# A pull request opened or merged without a new card line left Merge tied to the last build.
t_snaplivepr() {
  local now c=c20261116T100000-r-7 fields='.health | {landingPr, landingMerged}' open merged
  setup '[]'
  now=$(utcat "$EPOCHSECONDS")
  keptline "$c" 7 picked "$now"
  keptline "$c" 7 pushed "$now" '{"pr":42}'
  loop snapshot --live --fresh >/dev/null || fail "no initial snapshot"
  echo '{"number":42,"url":"https://example.com/pull/42","carried":["c8"]}' > "$ST/landingpr.json"
  open=$(CONVEYOR_SNAPWHY=kept loop snapshot --live | jq -cS "$fields")
  jq -e '.landingPr.number == 42 and .landingPr.cards == 2 and .landingMerged == null' <<<"$open" >/dev/null ||
    fail "kept read missed the open pull request or its earlier push: $open"
  [ "$open" = "$(loop snapshot --live --fresh | jq -cS "$fields")" ] || fail "build changed the open pull request"
  jq -cn --arg t "$now" '{number:42,merged:$t}' > "$ST/landingpr.json"
  merged=$(CONVEYOR_SNAPWHY=kept loop snapshot --live | jq -cS "$fields")
  jq -e --arg t "$now" --arg c "$c" '.landingPr == null and .landingMerged.merged == $t and
    .landingMerged.cards == [$c] and .landingMerged.issues == [7]' <<<"$merged" >/dev/null ||
    fail "kept read missed the merge: $merged"
  [ "$merged" = "$(loop snapshot --live --fresh | jq -cS "$fields")" ] || fail "build changed the merge"
}

# A push that wrote no new card line stayed invisible until the next full build.
t_snaplivepush() {
  local c=c20261116T100000-r-1 sha now before run
  setup '[]'
  git -C "$R" commit -q --allow-empty -m landing || fail "no landing"
  sha=$(git -C "$R" rev-parse HEAD)
  now=$(utcat "$EPOCHSECONDS")
  # Split parts have no landed row of their own to supply the push title.
  keptline "$c" 0 picked "$now" '{"noIssue":"Split part of #1","title":"Update the Board"}'
  keptline "$c" 0 landed "$now" "{\"sha\":\"$sha\",\"product\":true}"
  loop snapshot --live --fresh | jq -e '.health | .ahead == 1 and (.unpushed[0] |
    .name == "Split part of #1" and .title == "Update the Board")' >/dev/null || fail "missing ahead, split part name or title"
  before=$(cksum "$ST/snapshot.live.json")
  local -x CONVEYOR_SNAPWHY=kept
  run=$(jq -cn --argjson pid "$$" --arg t "$now" --arg sha "$sha" \
    '{pid:$pid,since:$t,started:$t,sha:$sha,stage:"tests",files:{chosen:["a","b"],done:[],failed:[]}}')
  echo "$run" > "$ST/pushing"
  loop snapshot --live | jq -e --arg t "$now" --arg c "$c" '.health |
    .ahead == 1 and .pushing.ahead == 1 and
    .pushing.stage == "tests" and .pushing.started == $t and [.pushing.cards[].card] == [$c] and
    [.unpushed[].card] == [$c] and .pushing.updated != null and
    .unpushed[0].title == "Update the Board" and .pushing.cards[0].title == .unpushed[0].title' >/dev/null || fail "the push missed its landing"
  jq '.files.done=["a"] | .files.failed=["a"]' <<<"$run" > "$ST/pushing"
  loop snapshot --live | jq -e '.health.pushing.files | .done == ["a"] and .failed == ["a"]' >/dev/null || fail "old test progress"
  echo '{' > "$ST/pushing"
  loop snapshot --live 2>"$T/$CASE/bad-push" | jq -e '.health.pushing.unknown' >/dev/null || fail "an unreadable push looked idle"
  grep -q 'pushing: invalid push record' "$T/$CASE/bad-push" || fail "missing push record diagnostic"
  local status
  status=$(loop status 2>"$T/$CASE/status-err") && [[ $status == *"unpushed: unknown"* ]] ||
    fail "status counted unreadable push records as zero: $status"
  jq -cn --arg t "$now" '{time:$t,ok:false,started:true}' > "$ST/pushlast"
  keptline "$c" 0 push "$now" "{\"sha\":\"$sha\",\"result\":\"fail\",\"reason\":\"rejected\"}"
  rm -f "$ST/pushing"
  loop snapshot --live | jq -e --arg t "$now" '.health | .pushing == null and .pushLast.ok == false and
    .ahead == 1 and
    .pushError.cards[0].title == "Update the Board" and
    .pushError.reason == "rejected" and .pushFails == 1 and .pushFailingSince == $t' >/dev/null ||
    fail "the first failure lost its count or start time"
  # Bug caught (review E4 / self-heals h5da238a50113): kept live snapshots (acts.py) and shell health (views.sh) must
  # report the current ahead count after a landing lands past the cached read, without rebuilding snapshot.live.json.
  git -C "$R" commit -q --allow-empty -m landing2 || fail "no second landing"
  loop snapshot --live | jq -e '.health | .pushing == null and .ahead == 2' >/dev/null ||
    fail "kept live snapshot left health.ahead stale after a new landing"
  loop health | jq -e '.pushing == null and .ahead == 2' >/dev/null ||
    fail "shell health reader left ahead stale or missing when idle"
  [ "$(cksum "$ST/snapshot.live.json")" = "$before" ] || fail "push progress rebuilt the snapshot"
}

# A kept read called a retried fix gone. A later success left the old failure time for the Foreman.
t_snapretriedpush() {
  local c=c20261117T100000-r-0
  setup '[]'
  keptline "$c" 0 picked 2026-11-17T10:00:00Z '{"mainRed":"aaaa"}'
  mv "$ST/cards.jsonl" "$ST/retried.jsonl"
  keptpushfailure "$c"
  keptsnap '{"belt":[],"health":{"loop":true,"state":"running","pushFails":1,"pushFailingSince":"2026-11-16T10:01:00Z"}}'
  keptread | jq -e --arg c "$c" '.health.pushError.fix | .card == $c and .state == "queued" and
    .needsYou == false and .name == "Main is red (aaaa)"' >/dev/null || fail "retried fix lost its name or looked gone"
  git -C "$R" update-ref refs/remotes/origin/main HEAD || fail "could not mark the landing pushed"
  keptread | jq -e '.health | .pushError == null and .pushFails == 0 and .pushFailingSince == null' >/dev/null ||
    fail "the successful push left a failure for the Foreman"
}

# land-branch left the old part in Needs you and Foreman's blocked lists. Keep the preceding build
# for each correction so a fresh build cannot hide a stale block.
t_snapreplacedpart() {
  local a c s check
  branchsetup
  fx_in 'splitcards c1-7 "$(jq -c ".[0]" "$STUB/issues.json")" '"'"'[{"title":"Part","doneWhen":["a"],"covers":[1],"dependsOn":[]}]'"'"' 1'
  a=$(jq -r '.cards[0].id' "$(nicards)")
  [ "$(nipick)" = "$a 0 false" ] || fail "the pick did not take part $a"
  lane "$a" part.txt change || fail "cannot make the branch of part $a"
  keptline "$a" 0 blocked "$(utcat "$EPOCHSECONDS")" '{"reason":"build failed"}'
  check='all(.needsYou, .health; [.blocked[].card] == $want and .waiting == [])'
  s=$(loop snapshot --fresh) && jq -e --argjson want "[\"$a\"]" "$check" <<<"$s" >/dev/null ||
    fail "the original block of part $a was missing"
  # Stop at the handoff. Returning to landbranch would require a closing line.
  fx_in 'card() { exit 0; }; landbranch '"$a"
  c=$(newest)
  [ "$RC" = 0 ] && [ -n "$c" ] && [ "$c" != "$a" ] || fail "land-branch did not replace $a: $(cat "$T/$CASE/run.out")"
  keptread | jq -e --argjson want '[]' "$check"' and (.recordsNow | .blocked == [] and .waiting == [])' >/dev/null ||
    fail "the kept snapshot still lists $a while $c runs"
  loop snapshot --fresh | jq -e --argjson want '[]' "$check" >/dev/null ||
    fail "the fresh snapshot still lists $a while $c runs"
  keptline "$c" 0 blocked "$(utcat "$EPOCHSECONDS")" '{"reason":"review failed"}'
  keptread | jq -e --arg c "$c" '[.recordsNow.blocked[].card] == [$c]' >/dev/null ||
    fail "recordsNow did not list only the new block $c"
  loop health | jq -e --arg c "$c" '[.blocked[].card] == [$c]' >/dev/null ||
    fail "Foreman's live health read did not list only the new block $c"
  loop snapshot --fresh | jq -e --argjson want "[\"$c\"]" "$check" >/dev/null ||
    fail "the fresh snapshot did not list only the new block $c"
}

# A closing line left a kept card in Landing and a fast pick in Queue. Only a second build
# from the same records can check both views against the build's push and issue rules.
t_snapendsnow() {
  local n c t old=2026-11-01T00:00:00Z sha pushed status view got want yes
  setup "$(for n in {1..13}; do issue "$n" 2026-11-01 P2; done | jq -sc '.[8].body = "Follow-up to #4"')"
  echo '4 15' > "$STUB/subs"
  fx_in 'names && printf %s "$YES"'
  yes=$(<"$T/$CASE/run.out")
  [ "$RC" = 0 ] && [ -n "$yes" ] || fail "no yes prefix"
  pushed=$(git -C "$R" rev-parse HEAD)
  # A later filing must not replay an old issue close after the issue reopened.
  c=c20261101T000000-belt-13
  keptline "$c" 13 picked "$old"
  keptline "$c" 13 landed "$old" "{\"sha\":\"$pushed\",\"product\":true}"
  keptline "$c" 13 pushed "$old"
  keptline "$c" 13 issue "$old"
  for n in {1..6}; do
    c=c20261101T000000-belt-$n
    keptline "$c" "$n" picked "$old"
    keptline "$c" "$n" worktree "$old" '{"account":"one"}'
    keptline "$c" "$n" test "$old" '{"result":"pass"}'
  done
  loop snapshot --fresh | jq -e '(.belt | length) == 6 and all(.belt[]; .step == "landing") and (.inFlight | length) == 6' >/dev/null \
    || fail "the kept snapshot did not start with six cards in Landing"
  snapback
  git -C "$R" commit -q --allow-empty -m landing || fail "no commit waiting for push"
  sha=$(git -C "$R" rev-parse HEAD)
  local CONVEYOR_NOW=$EPOCHSECONDS
  t=$(utcat "$CONVEYOR_NOW")
  for n in {1..12}; do
    c=c20261101T000000-belt-$n
    if ((n > 6)); then keptline "$c" "$n" picked "$t"; fi
    case $n in
      1|7) keptline "$c" "$n" landed "$t" "{\"sha\":\"$sha\",\"product\":true}" ;;
      2|8) keptline "$c" "$n" landed "$t" "{\"sha\":\"$pushed\",\"product\":true}"
           keptline "$c" "$n" pushed "$t" ;;
      3|9) if ((n == 3)); then
             keptline "$c" "$n" split "$t" '{"result":"split","split":{"mode":"on","hash":"h","size":{"areas":1,"chars":100,"doneWhen":1,"files":1},"verdict":"split","why":"two changes","filed":[],"cards":["slice1","slice2"]}}'
           fi
           keptline "$c" "$n" closed "$t" ;;
      4) keptline "$c" "$n" blocked "$t" '{"reason":"build failed"}' ;;
      10) keptline "$c" "$n" blocked "$t" "$(jq -cn --arg r "${yes}page changes" '{reason:$r}')" ;;
      5|11) keptline "$c" "$n" blocked "$t"
            # Retry moves the block out of the active records before the build resumes.
            tail -1 "$ST/cards.jsonl" >> "$ST/retried.jsonl"
            sed '$d' "$ST/cards.jsonl" > "$ST/resumed" && mv "$ST/resumed" "$ST/cards.jsonl" || fail "retry failed"
            keptline "$c" "$n" brief "$t" ;;
      6|12) keptline "$c" "$n" landed "$t" "{\"sha\":\"$pushed\",\"product\":true}"
            keptline "$c" "$n" blocked "$t" '{"filing":true,"reason":"filing failed"}'
            keptline "$c" "$n" pushed "$t" ;;
    esac
  done
  # A confirmed close must leave Open. A waiting split counts on the belt, and a changed
  # release needs both bodies. Losing any of these used to drop or miscount held rows.
  keptline c20261101T000000-belt-2 2 issue "$t"
  keptline c20261101T000000-belt-13 13 filed "$t"
  mkdir -p "$ST/released-bodies" && printf 'before' > "$ST/released-bodies/9.md" &&
    jq --arg t "$old" --arg sum "$(sha256sum < "$ST/released-bodies/9.md" | cut -d' ' -f1)" \
      '.held = [3,9] | .released["9"] = {at:$t, changed:"editor", sum:$sum}' "$ST/control.json" > "$ST/new" &&
    mv "$ST/new" "$ST/control.json" || fail "could not hold the split and edited issues"
  export CONVEYOR_NOW
  snapkept > "$T/$CASE/read" && jq -e '.recordsNewer and .recordsNow.landed == 2 and
    ([.belt[] | select(.step == "push") | .issue] | sort) == [1,7]' "$T/$CASE/read" >/dev/null || fail "the kept read missed a landing"
  mkdir -p "$T/$CASE/xdg/conveyor" && jq -n --arg m "$R" '{records: [{repo: "alpha", main: $m}]}' > "$T/$CASE/xdg/conveyor/host.json" || fail "no host"
  status=$(XDG_CONFIG_HOME=$T/$CASE/xdg CONVEYOR_FOREMAN_DIR=$T/$CASE/foreman CONVEYOR_FOREMAN_ASK="cat $T/$CASE/read" loop foreman status 2>&1)
  [[ $status == *"#1 push"* && $status != *"#1 landing"* ]] || fail "foreman status kept the old landing: $status"
  jq -e '(.open.count == 12) and any(.open.held[]; .issue == 13) and any(.open.issues[]; .issue == 3 and .countIn == "belt") and
    any(.open.held[]; .issue == 9 and .parent == 4 and .changed.before == "before" and .changed.now == "Follow-up to #4") and
    any(.open.held[]; .issue == 4 and .umbrella == [15]) and any(.needsYou.waiting[]; .issue == 10 and .sentence == "page changes")' "$T/$CASE/read" >/dev/null ||
    fail "the correction lost a close, split, edited follow-up, umbrella or card waiting for a yes: $(jq -c '[.open.count,.open.held,.needsYou.waiting]' "$T/$CASE/read")"
  # Losing the feed between build and read used to discard even the blocks Foreman reads from recordsNow.
  mv "$ST/snapgh/issues" "$T/$CASE/feed" || fail "no issues feed to remove"
  snapkept > "$T/$CASE/behind" 2> "$T/$CASE/error" &&
    grep -q 'cannot update the kept snapshot' "$T/$CASE/error" &&
    jq -e '.recordsNewer and (.recordsNow | .landed == 2 and any(.blocked[]; .issue == 4)
      and any(.waiting[]; .issue == 10) and [.started[].issue] == [11])
      and any(.belt[]; .issue == 11) and all(.belt[]; .issue != 7)' "$T/$CASE/behind" >/dev/null ||
    fail "missing issues feed lost the records update or showed a finished pick at work: $(<"$T/$CASE/error")"
  jq 'map(select(.number != 2))' "$STUB/issues.json" > "$STUB/open" && mv "$STUB/open" "$STUB/issues.json" || fail "could not close issue 2"
  view='{belt: ([.belt[] | {card, step, landed, stepAt, states: [select(.landed) | .track.steps[].state]}] | sort_by(.card)),
    counts: [.open.issues[] | {issue,countIn}], waiting: [.needsYou.waiting[] | {card,sentence}],
    queue: (.queue | {next,order,holding,waiting,skipped,cards,red}), held: (.open.held | sort_by(.issue)), split: .open.split,
    flight: ([.inFlight[].card] | sort), blocked: ([.needsYou.blocked[].card] | sort), unpushed: .health.unpushed,
    working: ([.belt[] | select(.landed == false)] | length), landed: ([.belt[] | select(.landed)] | length)}'
  got=$(jq -Sc "$view" "$T/$CASE/read") && want=$(snapfresh | jq -Sc "$view") && [ "$got" = "$want" ] \
    || fail "closing lines disagree with the build: kept $got fresh $want"
}

# Self-heals review, two bugs of the acts of a kept belt row whose card has a line since the build. Bug 1: a card that
# waited for room under the cap (shut takes it) and began landing since (shut refuses it) kept Stop, keep work and Start
# over. Bug 2: a card started since had no acts, so no button, though shut takes it.
t_snapactsnow() {
  local s t a=c20261101T000000-belt-7 c=c20261101T000000-belt-9
  setup "$(jq -cs . <(issue 7 2026-11-01 P2) <(issue 9 2026-11-01 P2))"
  # line <card> <issue> <time> <fields>: a card line as line() writes it (lib/records.sh), with those fields added.
  line() { jq -cn --arg c "$1" --argjson n "$2" --arg t "$3" --argjson x "$4" '{card: $c, issue: $n, step: $x.step, time: $t, tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: ""} + $x'; }
  { line "$a" 7 2026-11-01T00:00:00Z '{"step": "picked"}'; line "$a" 7 2026-11-01T00:00:01Z '{"step": "worktree", "pid": 4242, "started": "Sun Nov  1 00:00:01 2026"}'
    line "$a" 7 2026-11-01T00:00:02Z '{"step": "brief"}'; line "$a" 7 2026-11-01T00:00:03Z '{"step": "build"}'
    line "$a" 7 2026-11-01T00:00:04Z '{"step": "review", "result": "GO"}'; line "$a" 7 2026-11-01T00:00:05Z '{"step": "test", "result": "pass"}'
    line "$a" 7 2026-11-01T00:00:06Z '{"step": "start", "of": "land", "waitFor": "cap"}'; } >> "$ST/cards.jsonl" || fail "the card lines could not be written"
  s=$(loop snapshot --fresh) && jq -e --arg a "$a" '[.belt[] | select(.card == $a) | .acts] == [["shut"]]' <<<"$s" > /dev/null \
    || fail "the build does not give shut to $a, which waits for room under the cap: $(jq -c '[.belt[] | {card, step, acts}]' <<<"$s")"
  snapback; t=$(date -u +%Y-%m-%dT%H:%M:%SZ)
  { line "$a" 7 "$t" '{"step": "start", "of": "land"}'; line "$c" 9 "$t" '{"step": "picked"}'
    line "$c" 9 "$t" '{"step": "worktree", "pid": 4244, "started": "Sun Nov  1 00:00:09 2026"}'; line "$c" 9 "$t" '{"step": "brief"}'; } >> "$ST/cards.jsonl" \
    || fail "the card lines since could not be written"
  s=$(snapkept) || fail "the kept snapshot read failed: $s"
  jq -e --arg a "$a" '[.belt[] | select(.card == $a) | .acts] == [[]]' <<<"$s" > /dev/null \
    || fail "the kept row of $a, which began landing since, still offers the buttons shut refuses: $(jq -c --arg a "$a" '[.belt[] | select(.card == $a) | {step, acts}]' <<<"$s")"
  jq -e --arg c "$c" '[.belt[] | select(.card == $c) | .acts] == [["shut"]]' <<<"$s" > /dev/null \
    || fail "the row of $c, started since, has not the buttons shut takes: $(jq -c --arg c "$c" '[.belt[] | select(.card == $c) | {step, acts}]' <<<"$s")"
}

# Bug it catches (self-heals hac8ccb885e4c): when a card on the kept belt blocked after the snapshot and got a Foreman
# note, snapprint() added it to .needsYou.blocked but left it on .belt, so Pulse and the Board drew it as both running
# and blocked until the next full build.
t_snapnotebelt() {
  local s t a=c20261101T000000-belt-7 b=c20261101T000000-belt-9
  setup "$(jq -cs . <(issue 7 2026-11-01 P2) <(issue 9 2026-11-01 P2))"
  line() { jq -cn --arg c "$1" --argjson n "$2" --arg t "$3" --argjson x "$4" '{card: $c, issue: $n, step: $x.step, time: $t, tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: ""} + $x'; }
  { line "$a" 7 2026-11-01T00:00:00Z '{"step": "picked"}'; line "$a" 7 2026-11-01T00:00:01Z '{"step": "brief"}'
    line "$b" 9 2026-11-01T00:00:00Z '{"step": "picked"}'; line "$b" 9 2026-11-01T00:00:01Z '{"step": "brief"}'; } >> "$ST/cards.jsonl" \
    || fail "the card lines could not be written"
  s=$(loop snapshot --fresh) && jq -e --arg a "$a" --arg b "$b" '[.belt[].card] | sort == ([$a, $b] | sort)' <<<"$s" > /dev/null \
    || fail "both cards were not on the kept belt: $(jq -c '[.belt[].card]' <<<"$s")"
  snapback; t=$(date -u +%Y-%m-%dT%H:%M:%SZ)
  line "$a" 7 "$t" '{"step": "blocked", "result": "", "reason": "build failed"}' >> "$ST/cards.jsonl" \
    || fail "the blocked line could not be written"
  loop foreman note s1 "$a" --does "checking build failure" > /dev/null || fail "foreman note failed"
  s=$(snapkept) || fail "the kept snapshot read failed: $s"
  jq -e --arg a "$a" --arg b "$b" '([.needsYou.blocked[].card] | index($a) != null) and ([.belt[].card] == [$b])' <<<"$s" > /dev/null \
    || fail "noted blocked card $a was left on .belt or missing from .needsYou.blocked: $(jq -c '{belt: [.belt[].card], blocked: [.needsYou.blocked[].card]}' <<<"$s")"
}

# Bug it catches (review F1 / E1): on a kept live snapshot read, shutting an issue-free Tests page fix card (either
# removing an unpicked card from testactions/cards.json or closing a picked card in cards.jsonl) left
# fullTest.last.cases without closed:true, so Push & Checks kept claiming Conveyor was fixing the failure.
t_snapftclosed() {
  local s now unpicked=c20261229T000001-belt-0 picked=c20261229T000002-belt-0 run=c20261229T000003-belt-0 open=c20261229T000004-belt-0
  setup '[]'
  mkdir -p "$ST/testactions"
  jq -cn --arg u "$unpicked" --arg p "$picked" --arg r "$run" --arg o "$open" \
    '{cards: [{id:$u, card:null}, {id:$p, card:$r}, {id:$o, card:null}]}' > "$ST/testactions/cards.json"
  keptline "$run" 0 picked 2026-12-29T00:00:00Z '{"testFile":"p.test.sh"}'
  keptline "$run" 0 worktree 2026-12-29T00:00:01Z '{"pid":4242,"started":"Tue Dec 29 00:00:01 2026"}'
  keptline "$run" 0 blocked 2026-12-29T00:00:02Z '{"reason":"failed"}'
  keptsnap "$(jq -cn --arg u "$unpicked" --arg p "$picked" --arg o "$open" '
    {fullTest:{command:true,last:{kind:"run",state:"failed",time:"2026-12-29T00:00:00Z",cases:[
      {case:"u",verdict:"fix",issue:null,card:$u},
      {case:"p",verdict:"fix",issue:null,card:$p},
      {case:"o",verdict:"fix",issue:null,card:$o},
      {case:"i",verdict:"fix",issue:42}
    ]}},needsYou:{blocked:[],waiting:[],heldCards:[],covered:[]},belt:[],health:{}}')"
  cp -p "$ST/snapshot.json" "$ST/snapshot.live.json" || fail "could not copy kept live snapshot"
  snapback
  # Shut the unpicked card: updates testactions/cards.json without touching cards.jsonl.
  loop shut "$unpicked" >/dev/null || fail "shut unpicked failed"
  s=$(CONVEYOR_SNAPWHY=kept loop snapshot --live) || fail "kept read after unpicked shut failed"
  jq -e '[.fullTest.last.cases[] | {case, closed: (.closed // false)}]
    == [{case:"u",closed:true},{case:"p",closed:false},{case:"o",closed:false},{case:"i",closed:false}]' <<<"$s" >/dev/null \
    || fail "kept snapshot did not mark shut unpicked card closed: $(jq -c '.fullTest.last.cases' <<<"$s")"
  # Shut the picked card: writes a closed line for $run in cards.jsonl while $picked stays in cards.json.
  now=$(utcat "$EPOCHSECONDS")
  keptline "$run" 0 closed "$now" '{"reason":"shut by the owner"}'
  s=$(CONVEYOR_SNAPWHY=kept loop snapshot --live) || fail "kept read after picked shut failed"
  jq -e '[.fullTest.last.cases[] | {case, closed: (.closed // false)}]
    == [{case:"u",closed:true},{case:"p",closed:true},{case:"o",closed:false},{case:"i",closed:false}]' <<<"$s" >/dev/null \
    || fail "kept snapshot did not mark shut picked card closed: $(jq -c '.fullTest.last.cases' <<<"$s")"
  # Bug it catches (review E1): a card that landed and pushed before the next kept read has pushed as its last step in
  # recordsNow().ended, so the kept snapshot must use fixlist() over all landing lines and still mark it closed.
  local landrun=c20261229T000005-belt-0 sha
  sha=$(git -C "$R" rev-parse HEAD)
  jq -cn --arg p "$picked" --arg r "$run" --arg o "$open" --arg l "$landrun" \
    '{cards: [{id:$p, card:$r}, {id:$o, card:$l}]}' > "$ST/testactions/cards.json"
  touch -r "$ST/snapshot.live.json" "$ST/testactions/cards.json"
  keptline "$landrun" 0 picked 2026-12-29T00:00:00Z '{"testFile":"o.test.sh"}'
  keptline "$landrun" 0 landed "$now" "$(jq -cn --arg s "$sha" '{sha:$s}')"
  keptline "$landrun" 0 pushed "$now" "$(jq -cn --arg s "$sha" '{sha:$s}')"
  s=$(CONVEYOR_SNAPWHY=kept loop snapshot --live) || fail "kept read after landed+pushed failed"
  jq -e '[.fullTest.last.cases[] | {case, closed: (.closed // false)}]
    == [{case:"u",closed:true},{case:"p",closed:true},{case:"o",closed:true},{case:"i",closed:false}]' <<<"$s" >/dev/null \
    || fail "kept snapshot lost landing after push: $(jq -c '.fullTest.last.cases' <<<"$s")"
  # Bug it catches (self-heals hd6801bf21c67): closing a picked fix card moved its closed line to archive/ended.jsonl;
  # kept reads only searched live cards.jsonl and showed the archived closed card as open.
  local archcard=c20261229T000006-belt-0 archrun=c20261229T000007-belt-0
  jq -cn --arg p "$picked" --arg r "$run" --arg o "$open" --arg l "$landrun" --arg a "$archcard" --arg ar "$archrun" \
    '{cards: [{id:$p, card:$r}, {id:$o, card:$l}, {id:$a, card:$ar}]}' > "$ST/testactions/cards.json"
  mkdir -p "$ST/archive"
  jq -cn --arg c "$archrun" --arg t "$now" '{card:$c,issue:0,step:"closed",time:$t,reason:"archived"}' >> "$ST/archive/ended.jsonl"
  keptsnap "$(jq -cn --arg a "$archcard" '
    {fullTest:{command:true,last:{kind:"run",state:"failed",time:"2026-12-29T00:00:00Z",started:"2026-12-29T00:00:00Z",sha:"aaa1",cases:[
      {case:"a",verdict:"fix",issue:null,card:$a}
    ]}},needsYou:{blocked:[],waiting:[],heldCards:[],covered:[]},belt:[],health:{}}')"
  cp -p "$ST/snapshot.json" "$ST/snapshot.live.json" || fail "could not copy kept live snapshot"
  snapback
  s=$(CONVEYOR_SNAPWHY=kept loop snapshot --live) || fail "kept read with archived closed card failed"
  jq -e '[.fullTest.last.cases[] | {case, closed: (.closed // false)}] == [{case:"a",closed:true}]' <<<"$s" >/dev/null \
    || fail "kept snapshot missed archived closed fix card in archive/ended.jsonl: $(jq -c '.fullTest.last.cases' <<<"$s")"
  # Bug it catches (self-heals hca5feb1b9de6, #4984): after a concurrent refresh replaces snapshot.live.json between
  # acts.py reading run A and snapshot.sh opening $KEPT, snapshot.sh must not apply ftCases from run A onto run B, and
  # must not append a started card already on run B's belt beside its full row (while keeping one run B lacks).
  # Force the race by replacing snapshot.live.json with run B as soon as the real pylib.snapshot.acts call finishes.
  local runB pybin s1=c20261229T000020-belt-1 s2=c20261229T000021-belt-2
  pybin=$(type -P python3) || fail "python3 not found"
  keptline "$s1" 1 picked "$now" '{"title":"one"}'
  keptline "$s2" 2 picked "$now" '{"title":"two"}'
  runB=$(jq -cn --arg c "$s1" '{fullTest:{command:true,last:{kind:"run",state:"failed",time:"2026-12-29T01:00:00Z",started:"2026-12-29T01:00:00Z",sha:"bbb2",cases:[{case:"fromB",verdict:"fix"}]}},needsYou:{blocked:[],waiting:[],heldCards:[],covered:[]},belt:[{card:$c,issue:1,title:"one",step:"build",landed:false}],health:{}}')
  mkdir -p "$T/$CASE/racebin"
  cat > "$T/$CASE/racebin/python3" <<EOF
#!/usr/bin/env bash
"$pybin" "\$@"
rc=\$?
if [ "\$rc" = 0 ] && [[ " \$* " == *" pylib.snapshot.acts "* ]]; then
  printf '%s\n' ${runB@Q} > "\$RACE_KEPT"
fi
exit "\$rc"
EOF
  chmod +x "$T/$CASE/racebin/python3"
  rm -f "$ST/snapshot.live.json.acts"
  # No Zygote (ZYG_LOOP empty) so our PATH wrapper runs for pylib.snapshot.acts inside real snapshot.sh.
  s=$(PATH="$T/$CASE/racebin:$PATH" RACE_KEPT="$ST/snapshot.live.json" CONVEYOR_SNAPWHY=kept ZYG_LOOP='' loop snapshot --live) \
    || fail "kept read across concurrent refresh failed"
  jq -e '.fullTest.last.cases == [{case:"fromB",verdict:"fix"}]' <<<"$s" >/dev/null \
    || fail "ftCases from run A overwrote run B: $(jq -c '.fullTest.last' <<<"$s")"
  jq -e --arg c1 "$s1" --arg c2 "$s2" '
    (.belt | map(select(.card == $c1) | del(.acts))) == [{card:$c1,issue:1,title:"one",step:"build",landed:false}]
    and (.belt | map(select(.card == $c2)) | length == 1 and .[0].fromRecords == true)
    and (.belt | length == 2)
  ' <<<"$s" >/dev/null \
    || fail "belt duplicated $s1, lost its full row, or dropped $s2: $(jq -c '.belt' <<<"$s")"
}

# Bug it catches (review F2 / E2 / E7 / E8): with no Git remote, pushes() and views.sh walked all of main (or
# compared against a stale saved pushed commit that still resolved locally), reporting commits ahead instead of null;
# removing origin via git config alone missed snapactskey()'s cache; and dropping the saved pushed commit from the
# exclusion walk put already-pushed cards back under health.unpushed.
t_snapnoremote() {
  local sha sha2 now pushed_card=c20261229T000010-belt-1 unpushed_card=c20261229T000011-belt-2 s
  setup '[]'
  sha=$(git -C "$R" rev-parse HEAD)
  now=$(utcat "$EPOCHSECONDS")
  printf '%s origin main\n' "$sha" > "$ST/pushed"
  git -C "$R" update-ref refs/remotes/origin/main "$sha" || fail "could not set origin/main"
  keptline "$pushed_card" 1 landed "$now" "$(jq -cn --arg s "$sha" '{sha:$s,product:true}')"
  keptline "$pushed_card" 1 pushed "$now" "$(jq -cn --arg s "$sha" '{sha:$s}')"
  git -C "$R" -c user.name=t -c user.email=t@example.com commit -q --allow-empty -m ahead || fail "could not commit ahead"
  sha2=$(git -C "$R" rev-parse HEAD)
  keptline "$unpushed_card" 2 landed "$now" "$(jq -cn --arg s "$sha2" '{sha:$s,product:true}')"
  jq -cn --arg t "$now" --arg sha "$sha2" '{time:$t,ok:false,started:true,main:$sha,ahead:5}' > "$ST/pushlast"
  # Populate kept cache while origin exists (no push running): ahead is 1 and only $unpushed_card waits for a push.
  keptsnap '{"needsYou":{"blocked":[],"waiting":[],"heldCards":[],"covered":[]},"belt":[],"health":{"loop":true,"state":"running","only":null,"unpushed":[]}}'
  cp -p "$ST/snapshot.json" "$ST/snapshot.live.json" || fail "could not copy kept live snapshot"
  snapback
  s=$(CONVEYOR_SNAPWHY=kept loop snapshot --live) || fail "kept read with origin failed"
  jq -e --arg u "$unpushed_card" '.health | .ahead == 1 and ([.unpushed[].card] == [$u])' <<<"$s" >/dev/null \
    || fail "kept snapshot with origin did not report ahead=1 and only unpushed card: $(jq -c '.health | {ahead, unpushed}' <<<"$s")"
  # E7: remove origin via git config only (refs and state files stay unchanged); kept cache must miss and return ahead=null.
  git -C "$R" config --remove-section remote.origin || fail "could not remove remote.origin config"
  s=$(CONVEYOR_SNAPWHY=kept loop snapshot --live) || fail "kept read after config-only remote removal failed"
  jq -e --arg u "$unpushed_card" '.health | .ahead == null and .pushLast.ahead == null and ([.unpushed[].card] == [$u])' <<<"$s" >/dev/null \
    || fail "kept snapshot after config-only remote removal kept cached ahead or lost pushed exclusion: $(jq -c '.health | {ahead, pushLast, unpushed}' <<<"$s")"
  # E8: with origin/main ref also removed and a push running, fresh, kept, and shell readers must report ahead=null
  # while still excluding the already-pushed $pushed_card from unpushed.
  git -C "$R" update-ref -d refs/remotes/origin/main 2>/dev/null || :
  jq -cn --argjson pid "$$" --arg t "$now" --arg sha "$sha2" '{pid:$pid,since:$t,started:$t,sha:$sha,stage:"tests"}' > "$ST/pushing"
  s=$(loop snapshot --live --fresh) || fail "fresh snapshot failed"
  jq -e --arg u "$unpushed_card" '.health | .ahead == null and .pushing.ahead == null and .pushLast.ahead == null and ([.unpushed[].card] == [$u])' <<<"$s" >/dev/null \
    || fail "fresh snapshot reported ahead count or put pushed card back in unpushed: $(jq -c '.health | {ahead, pushing, pushLast, unpushed}' <<<"$s")"
  s=$(CONVEYOR_SNAPWHY=kept loop snapshot --live) || fail "kept snapshot failed"
  jq -e --arg u "$unpushed_card" '.health | .ahead == null and .pushing.ahead == null and .pushLast.ahead == null and ([.unpushed[].card] == [$u])' <<<"$s" >/dev/null \
    || fail "kept snapshot reported ahead count or put pushed card back in unpushed: $(jq -c '.health | {ahead, pushing, pushLast, unpushed}' <<<"$s")"
  s=$(loop health) || fail "loop health failed"
  jq -e --arg u "$unpushed_card" '.ahead == null and .pushing.ahead == null and .pushLast.ahead == null and ([.unpushed[].card] == [$u])' <<<"$s" >/dev/null \
    || fail "shell health reader reported ahead count or put pushed card back in unpushed: $(jq -c '{ahead, pushing, pushLast, unpushed}' <<<"$s")"
}
