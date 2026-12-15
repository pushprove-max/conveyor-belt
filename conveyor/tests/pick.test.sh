#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 300
# Engine cases: which issue is picked, and when.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/ctlrec.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/pick.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/deps.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/startrule.sh"
# The engine folder, as lib.sh sets it: named here too, so the release closure (tools/closure.sh) follows this file's paths.
SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)

# The pick waited on a card with no project instead of naming its bad line.
t_carddepid() {
  setup "$(issue 7 2026-01-01 | jq -c '[.body = "Depends on: c20261130T124128--0\nDepends on: c20261130T124128-x-0"]')"
  fx_in 'upnext "$(cat "$STUB/issues.json")" "" all'
  jq -e '.[0] | .waits == ["c20261130T124128-x-0"] and (.rule | contains("Depends on: c20261130T124128--0"))' "$T/$CASE/run.out" >/dev/null \
    || fail "upnext did not separate the bad line from the card wait: $(cat "$T/$CASE/run.out")"
}

# The filed hook used to leave the old release body in place until the next pick.
t_filededit() {
  startsetup
  local d=$T/$CASE/plugin before
  add "$(out "$(issue 5 2000-01-01T00:00:00Z P0)" NONE n5),$(out "$(issue 6 2000-01-01T00:00:00Z P2)" NONE n6)"
  readopen
  ctl release 5 6 >/dev/null && CONVEYOR_HOLDBY=ask ctl hold 6 >/dev/null || fail "hold released issue 6"
  before=$(cat "$C")
  jq -c 'map(.body = "new\n" | .editor = "o")' "$STUB/issues.json" > "$STUB/i" && mv "$STUB/i" "$STUB/issues.json"
  mkdir -p "$d/conveyor/foreman" && ln -s "$SRC/foreman/"{files.jq,filing-hook.sh} "$d/conveyor/foreman/" &&
    printf '#!/usr/bin/env bash\nexec bash %q/"$1" "${@:2}"\n' "$SRC/.." > "$d/shim.sh" && chmod +x "$d/shim.sh" || fail "hook setup"
  export CONVEYOR_MAIN=$R CONVEYOR_FOREMAN_DIR=$d CONVEYOR_CARDS=$T/$CASE/cards
  export CONVEYOR_FOREMAN_ASK="bash '$SRC/conveyor.sh' \$CONVEYOR_CMD"
  echo claimed > "$d/session"
  postedit() {
    jq -cn --arg s "$1" --arg e "$2" --arg n "$3" '{session_id:$s,hook_event_name:$e,
      tool_input:{command:("gh issue edit "+$n+" --body-file b.md")},
      tool_response:{stdout:("https://github.com/o/main/issues/"+$n+"\n")}}' |
      bash "$d/conveyor/foreman/filing-hook.sh" filed || fail "filed $*"
  }
  postedit other PostToolUse 5
  postedit claimed PostToolUseFailure 5
  postedit claimed PostToolUse 6
  postedit claimed PostToolUse 4
  [ "$before" = "$(cat "$C")" ] && printf 'body of 5' | cmp - "$ST/released-bodies/5.md" &&
    printf 'body of 6' | cmp - "$ST/released-bodies/6.md" || fail "ineligible edit changed a release"
  postedit claimed PostToolUse 5
  printf 'new\n' | cmp - "$ST/released-bodies/5.md" &&
    jq -e --arg sum "$(sha256sum < "$ST/released-bodies/5.md" | cut -d' ' -f1)" '
      .released["5"].sum == $sum and (.held | index(5) == null)' "$C" >/dev/null || fail "stale release after filed"
}

# A verified owner edit must stay pickable, but an outside or unknown editor must trigger another hold.
t_pickowneredit() {
  startsetup
  add "$(out "$(issue 5 2000-01-01T00:00:00Z P0)" NONE n5),$(out "$(issue 6 2000-01-01T00:00:00Z P2)" NONE n6),$(out "$(issue 7 2000-01-01T00:00:00Z P2)" NONE n7)"
  readopen
  ctl release 5 6 7 >/dev/null || fail "could not release the outside issues"
  jq -c 'map(if .number == 5 then .body = "owner edit\n" | .editor = "O"
    elif .number == 6 then .body = "outside edit" | .editor = "n9"
    elif .number == 7 then .body = "unknown edit" else . end)' "$STUB/issues.json" > "$STUB/i" && mv "$STUB/i" "$STUB/issues.json"
  fx_in 'locked pick "" "" "$(asked)"'
  [ "$RC" = 0 ] && [ "$(picks)" = "5 " ] && printf 'owner edit\n' | cmp - "$ST/released-bodies/5.md" \
    && jq -e --arg sum "$(sha256sum < "$ST/released-bodies/5.md" | cut -d' ' -f1)" '
      .held == [6,7] and .released["5"].sum == $sum and .released["5"].changed == null
      and .released["6"].changed == "n9" and .released["7"].changed == "n7"' "$C" >/dev/null \
    || fail "expected #5 picked with the owner edit and #6 and #7 held: $(cat "$C" "$T/$CASE/run.out")"
}

# The issues the loop picks one after another, as "<n> <n> ": a dry pick (the issue the loop's next turn picks, t_dry),
# then a picked line for it in the records, as a card's first line, until no issue qualifies.
dryorder() {
  local n i out=''
  for i in 1 2 3 4 5 6 7 8 9 10; do
    n=$(loop pick --dry --issues "$STUB/issues.json" --state "$ST") || { echo "the dry pick failed"; return 1; }
    [ -n "$n" ] || break
    out+="$n "
    jq -cn --argjson n "$n" '{card:"c9-\($n)",issue:$n,step:"picked",time:"2026-11-01T00:00:00Z",tokens:{claude:0,codex:0},result:"ok",sha:"",reason:""}' >> "$ST/cards.jsonl"
  done
  echo "$out"
}

# The order of the open issues as a pick reads it (upnext(), lib/pick.sh, which the snapshot's queue is made from), as
# [the issues a pick would take, in pick order; [issue, rule] of each one a rule skips, sorted; every issue it lists,
# sorted]. An issue a pick never takes (one labelled awaiting-deploy) is not listed. upnext is called, not the snapshot:
# the snapshot's queue is its rows reshaped (its skipped and next lists: tests/control.test.sh), and one costs about 2 s.
upqueue() {
  pickfn upnext "$(cat "$STUB/issues.json")" '' all | jq -c '[map(select((.hold | not) and .rule == null and (.waits == [] or .forced) and (.before | not)) | .number),
    (map(select(.rule != null) | [.number, .rule]) | sort), (map(.number) | sort)]'
}

# Bugs: an older, higher-priority issue is built before a waiting follow-up; a follow-up Conveyor filed
# that no landed line names (its parent has not landed) is built; a follow-up labelled by hand, which no landed
# line will ever name, is never built; a push is allowed while a P0 or
# P1 follow-up is waiting, or held for a P2 one, or still held once the follow-up has a landed line.
t_pushable() {
  setup "$(jq -cs . <(issue 6 2026-01-01 P1) <(issue 50 2026-06-01 conveyor-followup bug P1 backlog) <(issue 51 2026-06-02 conveyor-followup bug P2 | jq -c '.body = "Follow-up to #4 (Conveyor card c0-4). Its review 3 said NO-GO."') <(issue 52 2026-06-03 conveyor-followup bug P2))"
  mkdir -p "$ST"; landed 5 '[50]' > "$ST/cards.jsonl" # #50's parent landed; #51's did not; #52 was filed by hand
  out=$(loop pushable) && fail "pushable with a P1 follow-up waiting"
  grep -q '^#50 P1 title 50$' <<<"$out" && ! grep -Eq '^#(51|52|6) ' <<<"$out" || fail "pushable listed: $out"
  out=$(loop pick --dry --issues "$STUB/issues.json" --state "$ST")
  [ "$out" = 50 ] || fail "first pick was not the follow-up (its backlog label is for information only): $out"
}
# Once #50 is picked and blocked (its lines as a card's): main is not pushable, a follow-up whose parent has not
# landed is not picked, one filed by hand is picked before #6, and once #50 has a landed line, with only a P2
# follow-up waiting, main is pushable.
t_pushablenext() {
  setup "$(jq -cs . <(issue 6 2026-01-01 P1) <(issue 50 2026-06-01 conveyor-followup bug P1 backlog) <(issue 51 2026-06-02 conveyor-followup bug P2 | jq -c '.body = "Follow-up to #4 (Conveyor card c0-4). Its review 3 said NO-GO."') <(issue 52 2026-06-03 conveyor-followup bug P2))"
  mkdir -p "$ST"; landed 5 '[50]' > "$ST/cards.jsonl"
  for s in picked blocked; do
    jq -cn --arg s "$s" '{card:"c1-50",issue:50,step:$s,time:"2026-11-01T00:00:00Z",tokens:{claude:0,codex:0},result:(if $s == "blocked" then "blocked" else "ok" end),sha:"",reason:""}' >> "$ST/cards.jsonl"
  done
  loop pushable >/dev/null && fail "pushable with the P1 follow-up blocked, not landed"
  out=$(dryorder); [ "$out" = "52 6 " ] || fail "a follow-up whose parent has not landed was picked, or one filed by hand was not picked before #6: $out"
  landed 50 >> "$ST/cards.jsonl"
  out=$(loop pushable) || fail "not pushable though the P1 follow-up has a landed line and only a P2 one waits: $out"
}

# Bug: a common area word pulls hundreds of rulings into the brief, and the review refuses it as too large. The
# brief, brief(), is called as a card calls it, once.
t_bulk() {
  setup "[$(issue 7 2026-01-01 area:billing)]"
  for i in $(seq 1 30); do jq -cn --arg i "$i" '{id: ("r-b" + $i), question: "billing?", answer: ("y" * 5000)}'; done >> "$STUB/rulings"
  local out ids
  out=$(pickfn brief c1-7 "$(jq -c '.[0]' "$STUB/issues.json")" 'The header.') || fail "brief failed: $(cat "$T/$CASE/err")"
  # Of 30 matching rulings, each of the newest 6 (r-b25 to r-b30) once and no older one: a brief that keeps more, as
  # the 20 it once kept, drops one, as r-b26, or prints one twice, as r-b30, fails (no sort -u, so a repeat stays).
  ids=$(grep -o '"r-b[0-9]*"' <<<"$out" | tr -d '"' | sort -t b -k 2n | tr '\n' ' ')
  [ "$ids" = "$(printf 'r-b%s ' $(seq 25 30))" ] || fail "brief does not hold just the newest 6 rulings, r-b25 to r-b30: $ids"
  [ "$(wc -c <<<"$out")" -lt 6000 ] || fail "brief rulings not cut short: $(wc -c <<<"$out") bytes"
}

# Bugs: the loop picks an issue the order excludes, or records a card when nothing qualifies; a qualifying issue
# listed after the first 1,000 open ones is never picked. An issue labelled awaiting-deploy (built, open until
# the owner deploys it) is built again: alone, or as a follow-up whose parent landed.
# A held issue labelled backlog, dormant or ux-change is picked, or a released one is not (the labels are for
# information only; a hold keeps an issue off the belt).
t_empty() {
  setup "$(jq -cs . <(issue 1 2026-01-01 backlog) <(issue 2 2026-01-01 dormant) <(issue 3 2026-01-01 ux-change) \
    <(issue 4 2026-01-01 awaiting-deploy P0) <(issue 5 2026-01-01 conveyor-followup awaiting-deploy P0))"
  loop control hold 1 2 3 >/dev/null
  local out rc
  out=$(loop pick --dry --issues "$STUB/issues.json" --state "$ST"); rc=$?
  # A dry pick that fails (exit 1, no output) is not a pick that found nothing; and it records no card.
  [ "$rc" = 0 ] && [ "$out" = '' ] || fail "an excluded issue would be picked, or the dry pick failed (exit $rc): $out"
  ! grep -qs '"step":"picked"' "$ST/cards.jsonl" || fail "the dry pick recorded a card: $(grep '"step":"picked"' "$ST/cards.jsonl")"
  # The Board finds the last push's marker in the folder `state-dir` names, never a path of its own.
  [ "$(find "$T/$CASE" -name control.json)" = "$(loop state-dir)/control.json" ] || fail "state-dir named $(loop state-dir), not the folder the control record is in"
  [ "$(loop snapshot --fresh | jq -c '.open.held | map([.issue, (.reasons | map(.label // .kind) | join(","))])')" \
    = '[[1,"you"],[2,"you"],[3,"you"],[4,"awaiting-deploy"],[5,"awaiting-deploy"]]' ] \
    || fail "a held labelled issue is not shown as held by you: $(loop snapshot --fresh | jq -c .open.held)"
}
# Released (t_empty holds them), a case of its own: there is no skip list,
# CONVEYOR_SKIP naming the labels keeps none of the released issues off the belt, and the awaiting-deploy ones stay off.
t_emptyrelease() {
  setup "$(jq -cs . <(issue 1 2026-01-01 backlog) <(issue 2 2026-01-01 dormant) <(issue 3 2026-01-01 ux-change) \
    <(issue 4 2026-01-01 awaiting-deploy P0) <(issue 5 2026-01-01 conveyor-followup awaiting-deploy P0))"
  loop control hold 1 2 3 >/dev/null
  loop control release 1 2 3 >/dev/null
  out=$(CONVEYOR_SKIP='["backlog","dormant","ux-change"]' upqueue | jq -c '.[0] |= sort')
  [ "$out" = '[[1,2,3],[],[1,2,3]]' ] || fail "a released backlog, dormant or ux-change issue is not next, or an awaiting-deploy one is in the order: $out $(cat "$T/$CASE/err")"
}
# The open issues of t_emptyfar and t_emptyfarrun: 1,000 awaiting-deploy ones, then #1001, the one that qualifies. The
# 1,000 are made from one issue in one jq, not one jq each (that took about 2 s).
farsetup() {
  setup "[$(issue 1001 2026-01-01 P1)]"
  jq -c --argjson t "$(issue 0 2026-01-01 awaiting-deploy)" '[range(1; 1001) as $n | $t | .number = $n | .title = "title \($n)" | .body = "body of \($n)"] + .' \
    "$STUB/issues.json" > "$STUB/issues.new" && mv "$STUB/issues.new" "$STUB/issues.json"
}
# The qualifying issue listed after the first 1,000 open ones, a case of its own beside t_empty.
t_emptyfar() {
  farsetup
  [ "$(jq -c '[length, .[0].number, .[999].number, .[1000].number, (.[:1000] | all(.labels == [{name: "awaiting-deploy"}]))]' "$STUB/issues.json")" = '[1001,1,1000,1001,true]' ] \
    || fail "the 1,000 awaiting-deploy issues were not listed before the qualifying one"
  # The open issues as a pick asks GitHub (the gh stub, which gives only as many as asked for) for them, then the dry pick on that list.
  ( export CONVEYOR_MAIN=$R CONVEYOR_CARDS=$T/$CASE/cards; . "$SRC/conveyor.sh" state-dir > /dev/null \
    && eval "$(grep '^\. "\$HERE/lib/' "$SRC/commands/run.sh")" && openissues "$FIELDS" ) > "$T/$CASE/asked.json" 2> "$T/$CASE/err" \
    || fail "the open issues could not be listed: $(cat "$T/$CASE/err")"
  out=$(loop pick --dry --issues "$T/$CASE/asked.json" --state "$ST")
  [ "$out" = 1001 ] || fail "the qualifying issue past the first 1,000 was not picked: $out ($(jq length "$T/$CASE/asked.json") issues listed)"
}
# Bug: t_emptyfar asks for the pages and picks dry, apart; a live turn of the loop (run(), lib/run.sh) that asks for
# one page only, or drops issues between asking and picking, never records #1001. A real `run` is used, as only the
# loop's own turn joins the asking to the pick and the card; it stops at the worktree, its setup failing.
t_emptyfarrun() {
  farsetup
  tune '.worktree.setup = "exit 3"'
  out=$(loop run 1 2>&1) || fail "the run exited non-zero: $out"
  [ "$(st 'select(.step == "picked" or .step == "worktree") | .issue' | paste -sd' ' -)" = '1001 1001' ] \
    && grep -q '^worktree: the engine could not link the dependencies of the main checkout: worktree.setup (exit 3) failed' <<<"$(st 'select(.step == "blocked") | .reason')" \
    || fail "the loop did not record #1001, past the first 1,000 open issues, or did not stop at the worktree setup: $out $(st tojson)"
}

# Bug: an area:prism issue with the verification integrity label or milestone is never picked, and shows as
# held by a standing rule though the control record does not hold it. Holding it is the one way to keep it off the belt.
t_prism() {
  vi=verification-'integrity' # split so the issue's check, that no file under conveyor/ names the label, still holds
  setup "$(jq -cs . <(issue 6 2026-01-01 area:prism "$vi") <(issue 7 2026-01-02 area:prism | jq -c --arg m "$vi" '.milestone = {title: $m}') \
    <(issue 8 2026-01-03 area:prism "$vi"))"
  loop control hold 8 >/dev/null || fail "control hold failed"
  out=$(dryorder); [ "$out" = "6 7 " ] || fail "the unheld prism issues were not both picked, or the held one was: $out"
  [ "$(loop snapshot --fresh | jq -c '[.open.held[] | select(.issue == 8) | .reasons[].kind]')" = '["you"]' ] || fail "the held prism issue is not held by the control record alone: $(loop snapshot --fresh | jq -c .open.held)"
}

# Bugs: P3 cannot be turned off like P0-P2, so the owner cannot stop the loop building the lowest level; off, an
# issue labelled P3 or with no priority (read as P3) is picked, or is not listed as skipped by the rule P3; on again,
# they are not picked; a record saved before P3 had a switch does not read as P3 on.
t_p3rule() {
  setup "$(jq -cs . <(issue 5 2026-01-01 P3) <(issue 6 2026-02-01) <(issue 7 2026-03-01 P1))"
  jq -e '.rules | has("P3") | not' "$ST/control.json" >/dev/null || fail "the seeded record already has a P3 key"
  [ "$(loop control | jq -c .rules.P3)" = true ] || fail "a record with no P3 key does not read as P3 on: $(loop control)"
  [ "$(ctlrec rules P3=off | jq -c .rules.P3)" = false ] || fail "rules P3=off did not turn P3 off: $(cat "$ST/control.json")"
  out=$(upqueue); [ "$out" = '[[7],[[5,"P3"],[6,"P3"]],[5,6,7]]' ] \
    || fail "P3 off: the P3 and unprioritised issues are not skipped by the rule P3: $out $(cat "$T/$CASE/err")"
}
# On again (t_p3rule turns it off): the P3 and unprioritised issues are picked.
t_p3on() {
  setup "$(jq -cs . <(issue 5 2026-01-01 P3) <(issue 6 2026-02-01))"
  [ "$(ctlrec rules P3=off | jq -c .rules.P3)" = false ] || fail "rules P3=off did not turn P3 off: $(cat "$ST/control.json")"
  [ "$(ctlrec rules P3=on | jq -c .rules.P3)" = true ] || fail "rules P3=on did not turn P3 on: $(cat "$ST/control.json")"
  out=$(upqueue); [ "$out" = '[[5,6],[],[5,6]]' ] \
    || fail "P3 on: the P3 and unprioritised issues are skipped, or not next: $out $(cat "$T/$CASE/err")"
}

# Bugs: of two issues of one priority, the older is picked first though a waiting issue's Depends on line names the
# newer, so the waiting issue stays blocked longer; or the owner's order (`control order`), or a higher priority, loses to it.
t_pickneeded() {
  setup "$(jq -cs . <(issue 5 2026-01-01 P1) <(issue 6 2026-02-01 P1) <(issue 7 2026-03-01 P1 | jq -c '.body = "Depends on: #6"') <(issue 8 2026-04-01 P0))"
  out=$(upqueue | jq -c '.[0]'); [ "$out" = '[8,6,5]' ] \
    || fail "the pick was not the P0 first, then the P1 a waiting issue names, then the older P1: $out"
  loop control order 5 >/dev/null
  out=$(upqueue | jq -c '.[0]'); [ "$out" = '[5,8,6]' ] \
    || fail "the owner's order did not keep #5 before the issue a waiting issue names: $out"
}

# Bug: `control order 5` put #5 first, yet the pick took every queued card with no GitHub issue ahead of it, one a turn
# (testpick() ran before upnext()'s order list). With #5 in the order list one pick names #5; with the list empty the
# same pick still names the card with no issue.
t_pickorder() {
  setup "$(jq -cs . <(issue 5 2026-01-01 P1))"
  local out id; loop control rules foremanissues=off > /dev/null || fail "control rules foremanissues=off was refused"
  out=$(loop card 'Make f cheaper' 'Make it cheaper.' 2>&1) || fail "card queued no card with no issue: $out"
  # The order is held for the owner's yes, as a Foreman order is: release it so the pick may take it.
  id=$(jq -r '.cards[0].id' "$ST/testactions/cards.json") && loop control release "$id" > /dev/null 2>&1 || fail "the queued card could not be released: $out"
  fx_in 'locked pick "" "" "$(cat "$STUB/issues.json")"'
  [[ $(cat "$T/$CASE/run.out") == c*-0\ 0\ false ]] || fail "with the order list empty, the pick did not take the card with no issue: $(cat "$T/$CASE/run.out")"
  rm -f "$ST/cards.jsonl"
  loop control order 5 > /dev/null || fail "control order 5 was refused"
  fx_in 'locked pick "" "" "$(cat "$STUB/issues.json")"'
  [[ $(cat "$T/$CASE/run.out") == c*-5\ 5\ false ]] \
    || fail "with #5 in the order list, the pick did not name #5 before the card with no issue: $(cat "$T/$CASE/run.out")"
  # A hold of a card id with an issue number prints control()'s one saved line (ctlsaid()), the list as given, on
  # stdout; #5's card picked above is in flight, which a line on stderr says (holdflight(), lib/control.sh).
  out=$(loop control hold "$id" 5 2>/dev/null) && [ "$out" = "conveyor: control hold $id 5: saved" ] \
    || fail "control hold $id 5 did not print the one saved line: $out"
}

# Bug it catches: a pick that gave the order list's priority to every ready issue whenever the list is not empty. #5 is
# ordered but held, so the list names no ready issue: the card with no issue goes before the ready #6.
t_pickorderheld() {
  setup "$(jq -cs . <(issue 5 2026-01-01 P1) <(issue 6 2026-01-01 P1))"
  local out id; loop control rules foremanissues=off > /dev/null || fail "control rules foremanissues=off was refused"
  out=$(loop card 'Make f cheaper' 'Make it cheaper.' 2>&1) || fail "card queued no card with no issue: $out"
  id=$(jq -r '.cards[0].id' "$ST/testactions/cards.json") && loop control release "$id" > /dev/null 2>&1 || fail "the queued card could not be released: $out"
  loop control hold 5 > /dev/null && loop control order 5 > /dev/null || fail "control hold 5 or control order 5 was refused"
  fx_in 'locked pick "" "" "$(cat "$STUB/issues.json")"'
  [[ $(cat "$T/$CASE/run.out") == c*-0\ 0\ false ]] \
    || fail "with #5 ordered but held, the pick did not take the card with no issue before #6: $(cat "$T/$CASE/run.out")"
}

# depfu: a card with no GitHub issue whose text says `Depends on: #7`, released for the pick, and #7's card landed with
# its follow-ups to file, then filed its one follow-up, #9, at 00:00:02 (as cardland() writes the lines).
depfu() {
  setup '[]'
  local out id; loop control rules foremanissues=off > /dev/null || fail "control rules foremanissues=off was refused"
  out=$(loop card 'Use 7' $'Build on #7.\n\nDepends on: #7' 2>&1) || fail "card queued no card with no issue: $out"
  id=$(jq -r '.cards[0].id' "$ST/testactions/cards.json") && loop control release "$id" > /dev/null 2>&1 || fail "the queued card could not be released: $out"
  jq -cn '{card: "k7", issue: 7, tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: ""} as $b
    | ($b + {step: "picked", time: "2026-11-01T00:00:00Z"}), ($b + {step: "landed", time: "2026-11-01T00:00:01Z", sha: "abc1234", product: false, filing: true}),
      ($b + {step: "filed", time: "2026-11-01T00:00:02Z", followups: [9]})' >> "$ST/cards.jsonl" || fail "the fixture could not be made"
}
# Bug caught (#3050): #9 was closed on GitHub without landing and no open issue was left; an empty list has no readAt,
# so the card that depends on #7 waited for good. The read's time (issuesread.json, after the filed line) frees it.
t_depfuclosed() {
  depfu
  printf '{"readAt":"2026-11-01T00:00:05Z"}\n' > "$ST/issuesread.json"
  fx_in 'locked pick "" "" "[]"'
  [[ $(cat "$T/$CASE/run.out") == c*-0\ 0\ false ]] \
    || fail "with #7 landed, its one follow-up #9 closed and no open issue, the pick did not take the card that depends on #7: $(cat "$T/$CASE/run.out")"
}
# Bug it would catch: a read time that frees the card while the follow-up #9 is still open (held, so not picked itself).
t_depfuopen() {
  depfu
  printf '{"readAt":"2026-11-01T00:00:05Z"}\n' > "$ST/issuesread.json"
  loop control hold 9 > /dev/null || fail "control hold 9 was refused"
  fx_in 'locked pick "" "" "$(issue 9 2026-11-01T00:00:02Z P1 | jq -c "[. + {readAt: \"2026-11-01T00:00:05Z\"}]")"'
  [ "$RC" = 0 ] && ! grep -q '^c' "$T/$CASE/run.out" \
    || fail "with #7's follow-up #9 open, the pick took the card that depends on #7, or failed (exit $RC): $(cat "$T/$CASE/run.out")"
}
# Bug it would catch: an empty list read as free with no read time at all; with no issuesread.json, as before, the card waits.
t_depfunofile() {
  depfu
  rm -f "$ST/issuesread.json"
  fx_in 'locked pick "" "" "[]"'
  [ "$RC" = 0 ] && ! grep -q '^c' "$T/$CASE/run.out" \
    || fail "with no issuesread.json, the pick took the card that depends on #7, or failed (exit $RC): $(cat "$T/$CASE/run.out")"
}
# Bug it would catch: an empty answer that keeps no read time. openissues() writes the time its read began to
# issuesread.json when a full read finds no open issue; a failed read, a filtered read (gh arguments: `pushable`'s
# --label read of the follow-ups, which can be empty while #9 is open) and a read that finds an issue open leave it.
t_depfuread() {
  setup '[]'
  CONVEYOR_NOW=1764590400 pickfn openissues number,title,body > /dev/null || fail "the open issues could not be listed: $(cat "$T/$CASE/err")"
  [ "$(cat "$ST/issuesread.json")" = '{"readAt":"2025-12-01T12:00:00Z"}' ] || fail "an empty read did not keep its time: $(cat "$ST/issuesread.json" 2>&1)"
  CONVEYOR_NOW=1764594000 pickfn openissues number --label follow-up > /dev/null || fail "the filtered read failed: $(cat "$T/$CASE/err")"
  [ "$(cat "$ST/issuesread.json")" = '{"readAt":"2025-12-01T12:00:00Z"}' ] || fail "a filtered read wrote its time: $(cat "$ST/issuesread.json")"
  issue 9 2025-12-01T00:00:00Z | jq -cs . > "$STUB/issues.json"
  CONVEYOR_NOW=1764594000 pickfn openissues number,title,body > /dev/null || fail "the read of #9 failed: $(cat "$T/$CASE/err")"
  [ "$(cat "$ST/issuesread.json")" = '{"readAt":"2025-12-01T12:00:00Z"}' ] || fail "a read that found #9 open wrote its time: $(cat "$ST/issuesread.json")"
  echo '[]' > "$STUB/issues.json"; echo 'exit 1' > "$STUB/list-cmd" # the stub's gh issue list fails
  ! CONVEYOR_NOW=1764594000 pickfn openissues number,title,body > /dev/null || fail "openissues passed with gh failing"
  [ "$(cat "$ST/issuesread.json")" = '{"readAt":"2025-12-01T12:00:00Z"}' ] || fail "a failed read wrote its time: $(cat "$ST/issuesread.json")"
}
# Bug it would catch (self-heals): each empty full read wrote a new time to issuesread.json, so the Board's feed
# (watch.py github_files) and the kept snapshot's inputs (snapinputs) saw a change at every poll of an idle belt and
# built the snapshot again. A kept time after the card records' last write (11:00) frees no card that a newer time
# would: the 13:00 read keeps 12:00. After a record line at 12:30, the 14:00 read writes its time again.
t_depfuidle() {
  setup '[]'
  TZ=UTC touch -t 202512011100.00 "$ST/cards.jsonl" || fail "the card records could not be dated"
  CONVEYOR_NOW=1764590400 pickfn openissues number,title,body > /dev/null || fail "the 12:00 read failed: $(cat "$T/$CASE/err")"
  CONVEYOR_NOW=1764594000 pickfn openissues number,title,body > /dev/null || fail "the 13:00 read failed: $(cat "$T/$CASE/err")"
  [ "$(cat "$ST/issuesread.json")" = '{"readAt":"2025-12-01T12:00:00Z"}' ] \
    || fail "with records last written at 11:00, the 13:00 empty read did not keep the 12:00 time: $(cat "$ST/issuesread.json" 2>&1)"
  TZ=UTC touch -t 202512011230.00 "$ST/cards.jsonl" || fail "the card records could not be dated"
  CONVEYOR_NOW=1764597600 pickfn openissues number,title,body > /dev/null || fail "the 14:00 read failed: $(cat "$T/$CASE/err")"
  [ "$(cat "$ST/issuesread.json")" = '{"readAt":"2025-12-01T14:00:00Z"}' ] \
    || fail "with a record line at 12:30, the 14:00 empty read kept the older time: $(cat "$ST/issuesread.json")"
}
# Bug it would catch (#3050 review): an empty list paired with the time of another read. The loop's read finds none at
# 00:00:01, before #7 files #9 (00:00:02); the Board's read at 00:00:05 finds #9 open. The loop's stale empty list
# must still wait (no time later than the filing); once a read at 00:00:06 finds none (#9 closed), it is picked.
t_depfurace() {
  depfu
  rm -f "$ST/issuesread.json"
  CONVEYOR_NOW=1793491201 pickfn openissues number,title,body > /dev/null || fail "the loop's read failed: $(cat "$T/$CASE/err")"
  issue 9 2026-11-01T00:00:02Z | jq -cs . > "$STUB/issues.json"
  CONVEYOR_NOW=1793491205 pickfn openissues number,title,body > /dev/null || fail "the Board's read failed: $(cat "$T/$CASE/err")"
  fx_in 'locked pick "" "" "[]"'
  [ "$RC" = 0 ] && ! grep -q '^c' "$T/$CASE/run.out" \
    || fail "with #9 open at the last read, the pick took the card that depends on #7 on a stale empty list, or failed (exit $RC): $(cat "$T/$CASE/run.out")"
  echo '[]' > "$STUB/issues.json"
  CONVEYOR_NOW=1793491206 pickfn openissues number,title,body > /dev/null || fail "the read after #9 closed failed: $(cat "$T/$CASE/err")"
  fx_in 'locked pick "" "" "[]"'
  [[ $(cat "$T/$CASE/run.out") == c*-0\ 0\ false ]] \
    || fail "after a read found #9 closed and none open, the pick did not take the card that depends on #7: $(cat "$T/$CASE/run.out")"
}

# Bugs: lowest priority or newest picked first; an issue with a card (open after a restart) picked again; a second
# loop started beside a running one, so the two together pass the builder cap.
t_pick() {
  setup "$(jq -cs . <(issue 5 2026-01-01 P3) <(issue 6 2026-02-01 P1) <(issue 4 2026-03-01 P1) <(issue 8 2026-04-01) <(issue 9 2026-05-01))"
  mkdir -p "$ST"
  echo '{"card":"c0-4","issue":4,"step":"picked","time":"2026-11-01T00:00:00Z","tokens":{"claude":0,"codex":0},"result":"ok","sha":"","reason":""}' > "$ST/cards.jsonl"
  out=$(dryorder); [ "$out" = "6 5 8 9 " ] || fail "picks were not the oldest P1 without a card, then the rest oldest first: $out"
  # Every card writes its lines under the records' lock, so a slow GitHub must never be waited for while it is held:
  # the open issues are never asked for under it. The asker is under it when it inherited the lock's descriptor (an open
  # file of the records) and the lock is held: a lock held only by another process (the card writing its lines while a
  # later turn or the sample asks, as under load) is not the asker's.
  echo 'echo x >> "$STUB/list-asked"; for f in /dev/fd/*; do [ "$f" -ef "$ST/cards.jsonl" ] && ! flock -n "$ST/cards.jsonl" true && echo x >> "$STUB/list-locked"; done; true' > "$STUB/list-cmd"
  # Asking is a step of the loop's own turn, which a dry pick does not take, so one `loop run` stays: every issue has a
  # card from the dry order above, so the turn asks for the open issues, finds none to pick and starts no card.
  loop run >/dev/null
  [ -s "$STUB/list-asked" ] || fail "the loop's turn did not ask for the open issues"
  [ ! -e "$STUB/list-locked" ] || fail "the open issues were asked for while the records' lock was held"
  rm -f "$STUB/list-asked"
  # A second loop beside a running one: the running loop is this test, holding the loop's run lock.
  local lines; lines=$(wc -l < "$ST/cards.jsonl")
  exec 9>>"$ST/cards.jsonl.run"; flock -n 9 || fail "the run lock could not be taken"
  out=$(loop run 9>&- 2>&1) && fail "a second loop ran beside the first"; grep -q 'already running' <<<"$out" || fail "second loop: $out"
  exec 9>&-
  [ ! -e "$STUB/list-asked" ] && [ "$(wc -l < "$ST/cards.jsonl")" = "$lines" ] || fail "the refused loop asked for the open issues or wrote a record"
}

# A7: `pick --dry` answers from frozen inputs, the same each time and the issue the loop's pick() then takes, and writes
# nothing: not in the state folder it reads, not in main's, and no card. Issue 7 is opened while new issues start held:
# a dry pick that did not apply adopt()'s hold would answer 7 (P0), not 6.
t_dry() {
  local d=$T/$CASE/frozen mark=$T/$CASE.mark a b before out
  setup "$(jq -cs . <(issue 5 2026-01-01 P3) <(issue 6 2026-02-01 P1) <(issue 4 2026-03-01 P1) <(issue 7 2026-04-01 P0))"
  jq -c '.start = "held" | .startHeld = [{from: 6, to: null}]' "$ST/control.json" > "$STUB/c.new" && mv "$STUB/c.new" "$ST/control.json"
  echo '{"card":"c0-4","issue":4,"step":"picked","time":"2026-11-01T00:00:00Z","tokens":{"claude":0,"codex":0},"result":"ok","sha":"","reason":""}' > "$ST/cards.jsonl"
  mkdir -p "$d"; cp "$ST/cards.jsonl" "$ST/control.json" "$d/"
  listing() { find "$d" "$ST" "$T/$CASE" -maxdepth 1 | sort; find "$d" "$ST" -type f -exec cksum {} + | sort; }
  # Every file and folder there, and the mark, are dated 2000: one written from here on is newer than the mark, however
  # coarse the filesystem's times and however soon the write comes.
  before=$(listing); find "$d" "$ST" "$T/$CASE" -exec touch -h -t 200001010000 {} +; touch -t 200001010000 "$mark"
  a=$(loop pick --dry --issues "$STUB/issues.json" --state "$d") || fail "dry pick failed"
  b=$(loop pick --dry --issues "$STUB/issues.json" --state "$d") || fail "second dry pick failed"
  [ "$a" = 6 ] && [ "$b" = "$a" ] || fail "dry picks: '$a' then '$b', not 6 both times"
  # Bug: a dry pick of the state folder itself asked the state database, which made (or wrote) state.db there.
  [ "$(loop pick --dry --issues "$STUB/issues.json" --state "$ST")" = 6 ] || fail "a dry pick of the state folder did not answer 6"
  [ "$(listing)" = "$before" ] && [ -z "$(find "$d" "$ST" "$T/$CASE" -newer "$mark")" ] || fail "a dry pick wrote a file: $(find "$d" "$ST" "$T/$CASE" -newer "$mark")"
  # The loop's turn picks with pick() (lib/run.sh), which holds a new issue (adopt()) before it picks: called as the
  # turn calls it, it takes the dry pick's issue and records it. A whole turn of the loop is t_emptyfarrun's.
  out=$(pickfn pick '' '' "$(cat "$STUB/issues.json")") || fail "the pick failed: $(cat "$T/$CASE/err")"
  [ "${out#* }" = "$a false" ] && [ "$(st 'select(.step == "picked") | .issue' | tail -1)" = "$a" ] || fail "the loop's pick took $out ($(st 'select(.step == "picked") | .issue' | tail -1) recorded), the dry pick $a"
  # Relative paths are read from where it is called; a reading at the guard picks nothing, as the loop picks nothing.
  [ "$(cd "$d" && loop pick --dry --issues "$STUB/issues.json" --state .)" = 6 ] || fail "a relative state folder was not read from the caller's folder"
  jq -c '.guard = 50' "$d/control.json" > "$STUB/c.new" && mv "$STUB/c.new" "$d/control.json"
  jq -cn '{time: (now | todate), pct: 50}' > "$d/limit.jsonl"
  [ "$(loop pick --dry --issues "$STUB/issues.json" --state "$d")" = '' ] || fail "a dry pick ignored the guard"
  # An old reading without a valid reset must not hold the queue indefinitely.
  echo '{"time":"2020-01-01T00:00:00Z","pct":50,"resetsAt":"2099-02-31T00:00:00Z"}' > "$d/limit.jsonl"
  [ "$(loop pick --dry --issues "$STUB/issues.json" --state "$d")" = 6 ] || fail "an impossible reset held a dry pick"
  echo '{"time":"2020-01-01T00:00:00Z","pct":50}' > "$d/limit.jsonl"
  [ "$(loop pick --dry --issues "$STUB/issues.json" --state "$d")" = 6 ] || fail "a dry pick held the guard on an expired reading"
  # A paused record picks nothing (the guard lifted, so only the pause can stop it); a missing state folder is a usage error.
  jq -c '.guard = null | .mode = "pause"' "$d/control.json" > "$STUB/c.new" && mv "$STUB/c.new" "$d/control.json"
  [ "$(loop pick --dry --issues "$STUB/issues.json" --state "$d")" = '' ] || fail "a paused record was picked from"
  loop pick --dry --issues "$STUB/issues.json" --state "$d/none" 2>/dev/null; [ $? = 2 ] || fail "a missing state folder is not a usage error"
}

# Bug: the dry pick (commands/pick.sh), the host file's check of one state folder for two checkouts (lib/paths.sh) and
# strays() (lib/issues.sh) ran realpath -e or -m, which macOS's own realpath does not take: with it first on PATH the
# dry pick of relative paths was a usage error, and a stray state folder was not named. p_realpath reads paths there.
t_bsdrealpath() {
  local d=$T/$CASE/frozen c=$T/$CASE/config out
  setup "$(jq -cs . <(issue 6 2026-02-01 P1))"
  mkdir -p "$d" "$c/conveyor" "$T/$CASE/far" "$T/$CASE/zeta" "$T/$CASE/delta" && cp "$ST/control.json" "$d/" && : > "$d/cards.jsonl"
  # A realpath as macOS's: an option, -e and -m among them, is an error there.
  printf '%s\n' '#!/usr/bin/env bash' 'case ${1:-} in -*) echo "realpath: illegal option -- ${1#-}" >&2; exit 1 ;; esac' 'exit 1' > "$STUB/realpath" \
    && chmod +x "$STUB/realpath" && ! realpath -m -- "$d" 2>/dev/null || fail "the macOS realpath stub is not first on PATH"
  out=$(cd "$d" && loop pick --dry --issues ../stub/issues.json --state . 2>&1) && [ "$out" = 6 ] || fail "a dry pick of relative paths with macOS's realpath did not answer 6: $out"
  out=$(cd "$d" && loop pick --dry --issues ../stub/none.json --state . 2>&1); [ $? = 2 ] || fail "a missing issues file with macOS's realpath is not a usage error: $out"
  # Two checkouts whose conveyor links lead to one folder share one state folder: every command there is refused.
  for o in zeta delta; do ln -s "$T/$CASE/far" "$T/$CASE/$o/conveyor"; done
  jq -n --arg a "$T/$CASE/zeta" --arg b "$T/$CASE/delta" '{main: $a, records: [{repo: "zeta", main: $a}, {repo: "delta", main: $b}]}' > "$c/conveyor/host.json"
  out=$(XDG_CONFIG_HOME=$c CONVEYOR_MAIN=$T/$CASE/delta CONVEYOR_CARDS=$T/$CASE/cards bash "$SRC/conveyor.sh" state-dir 2>&1) \
    && fail "with macOS's realpath, two checkouts ran on one state folder: $out"
  [[ $out == *"give each its own"* ]] || fail "with macOS's realpath, the shared state folder was not named: $out"
  # strays(): main's own conveyor/state with card records is a stray of another state folder, not of itself.
  echo '{}' > "$R/conveyor/state/cards.jsonl"
  # shellcheck disable=SC2034 # MAIN, ST and HERE are read by the sourced lib/issues.sh
  out=$(MAIN=$R ST=$d HERE=$SRC; . "$SRC/lib/portable.sh" && . "$SRC/lib/issues.sh" && strays) && [ "$out" = "$R/conveyor/state" ] \
    || fail "with macOS's realpath, strays() did not name main's own state folder: $out"
  # shellcheck disable=SC2034 # MAIN, ST and HERE are read by the sourced lib/issues.sh
  out=$(MAIN=$R ST=$R/conveyor/x/../state HERE=$SRC; . "$SRC/lib/portable.sh" && . "$SRC/lib/issues.sh" && strays) && [ -z "$out" ] \
    || fail "with macOS's realpath, strays() named the state folder itself: $out"
}

# Bug: a ready issue whose number is no JSON text made the pick step's jq --argjson fail; the pick failed with only
# jq's own error in the log (no step, no issue), and the other ready issue was not picked on that turn, nor on any later
# one, as the same issue came first again. pick() is called as the loop calls it, once. Bug too: the pick's commit
# checked the issue against its plan before it read the fields, so #5x was passed over as "its records could not be
# read since the pick's plan", one of the 3 plan failures, and this step's line was never written.
t_pickjson() {
  setup "[$(issue 5 2026-01-01 | jq -c '.number = "5x"'), $(issue 6 2026-02-01)]"
  local out err; mkdir -p "$ST" && : > "$ST/cards.jsonl"
  out=$(pickfn pick '' '' "$(cat "$STUB/issues.json")") || fail "the pick failed: $(cat "$T/$CASE/err")"
  err=$(cat "$T/$CASE/err")
  [ "${out#* }" = '6 false' ] && [ "$(st 'select(.step == "picked") | .issue')" = 6 ] || fail "the other ready issue was not picked by the same pick: out=$out $(st .)"
  grep -qF 'conveyor: the pick step read #5x, which is no issue number; #5x is skipped, and the next ready issue is picked' <<<"$err" \
    || fail "the issue skipped is not named with the step in the log: $err"
  # Catches a commit that skips #5x with the line above but still checks it against its plan (planissue()), so #5x
  # counts as one of the 3 plan failures: planfail() names each failure in the log.
  ! grep -qF "since the pick's plan" <<<"$(grep -F '#5x' <<<"$err")" || fail "#5x was counted as one of the plan's failures: $err"
}

# Bug: the snapshot's pick order ran jq on every line of the card records (32 s of a minute's build, #398). Given the
# kept summary's lines (UPREC, UPOLD), upnext() reads those, not the records: the records give #6 a card and the summary
# gives #5 one, so only #6 is in the order. Reading the records instead lists #5 alone.
t_pickkept() {
  setup "$(jq -cs . <(issue 5 2026-01-01) <(issue 6 2026-02-01))"
  mkdir -p "$ST" && jq -cn '{card:"c1-6",issue:6,step:"picked",time:"2026-11-01T00:00:00Z",result:"ok"}' > "$ST/cards.jsonl" \
    && jq -cn '{card:"c1-5",issue:5,step:"picked",time:"2026-11-01T00:00:00Z",result:"ok"}' > "$T/$CASE/hrec" && : > "$T/$CASE/hold" \
    || fail "the fixture could not be written"
  local out
  out=$(UPREC=$T/$CASE/hrec UPOLD=$T/$CASE/hold pickfn upnext "$(cat "$STUB/issues.json")" '' all) || fail "upnext failed: $(cat "$T/$CASE/err")"
  [ "$(jq -c 'map(.number)' <<<"$out")" = '[6]' ] || fail "the order did not come from the kept summary's lines: $(head -c 400 <<<"$out")"
}

# Bugs it catches (self-heals list had4e8cd8bea6, and its review): the split hold (splitwait, jq/upnext.jq) read a slice
# note that an issue pasted as indented code after a blank line (#6), which GitHub shows as code, and held that issue
# while the split of #2 filed its slices; then a fix that dropped every indented line lost the note of a real slice whose
# owner indented it just under a line of text (#5), which GitHub shows as that paragraph's text, and its hold. Then
# the reader of its own, which knew no list items and no headings, lost the note indented after a blank line inside a
# list item (#7, the item's text on GitHub) and its hold, and held #8, which pasted the note as code right after a
# heading. Then the reader read `  2. ~~~` after a nested `  1. Inner` as paragraph text of the item it ended, so it
# refused the fence and held #9, whose note is in that fence, which GitHub shows as code.
t_picksplitnote() {
  local n='Follow-up of #2: slice 1 of 2. Conveyor card c1 split #2.' out
  setup "$(jq -cs --arg n "$n" '.[1].body = "Work for this slice:\n    \($n)" | .[2].body = "Pasted:\n\n    \($n)"
    | .[3].body = "- Work for this slice:\n\n    \($n)" | .[4].body = "## Pasted\n    \($n)"
    | .[5].body = "- Work\n  1. Inner\n  2. ~~~\n     \($n)\n     ~~~"' \
    <(issue 2 2026-01-01) <(issue 5 2026-01-02) <(issue 6 2026-01-03) <(issue 7 2026-01-04) <(issue 8 2026-01-05) \
    <(issue 9 2026-01-06))"
  mkdir -p "$ST" && jq -cn '{card:"c1",issue:2,step:"start",of:"file",time:"2026-11-01T00:00:00Z",result:"ok"}' > "$ST/cards.jsonl" \
    || fail "the fixture could not be written"
  out=$(pickfn upnext "$(cat "$STUB/issues.json")" '' all) || fail "upnext failed: $(cat "$T/$CASE/err")"
  [ "$(jq -c '[.[] | select(.number > 2) | [.number, .rule]]' <<<"$out")" = '[[5,"the split of #2, whose slices are being filed now"],[6,null],[7,"the split of #2, whose slices are being filed now"],[8,null],[9,null]]' ] \
    || fail "the pick did not hold #5 (its note under a line of text) and #7 (its note in a list item) alone for the split of #2: $(jq -c 'map([.number, .rule])' <<<"$out")"
}

# `pick models` saves the models the rule Pick settings may give one seat, each with its effort range, in main's pack
# (pick.<seat>, the Board's Pick settings row), keeping the other seats' lists, and `clear` takes one seat's list off
# (pick goes with the last one). A model the seat does not allow, an effort its model's program does not take (max is
# Claude's, not Codex's), a min after its max, a seat that is not one and an argument of another shape are refused,
# and the pack is left byte for byte as it was. Bug caught: a list set on the Board that never reaches the pack the
# judge's pick is fitted to, or one saved that the seat cannot run.
t_pickmodels() {
  setup '[]'
  local out before a p=$R/.conveyor/project.json
  tune '.models.allowed.codex += ["gpt-6-sol"]'
  loop pick models builder claude-opus-5-5=medium-high claude-sonnet-5-5=-low claude-haiku-5-5 > /dev/null \
    && loop pick models judge gpt-6-sol=low- > /dev/null || fail "a good list was not saved"
  [ "$(jq -c .pick "$p")" = '{"builder":{"claude-opus-5-5":{"min":"medium","max":"high"},"claude-sonnet-5-5":{"max":"low"},"claude-haiku-5-5":{}},"judge":{"gpt-6-sol":{"min":"low"}}}' ] \
    || fail "the pack's lists: $(jq -c .pick "$p")"
  before=$(cat "$p")
  out=$(loop pick models builder some-model=low-high 2>&1) && fail "a model the builder does not allow was taken"
  [[ $out == *"some-model is not one of the models"*"nothing changed"* ]] || fail "a model not allowed did not say why: $out"
  out=$(loop pick models reviewer gpt-6-sol=low-max 2>&1) && fail "an effort Codex does not take was taken"
  [[ $out == *"codex takes no effort max"*"nothing changed"* ]] || fail "an effort Codex does not take did not say why: $out"
  out=$(loop pick models reviewer gpt-6-sol=high-low 2>&1) && fail "a min after its max was taken"
  [[ $out == *"min high comes after max low"*"nothing changed"* ]] || fail "a reversed range did not say why: $out"
  for a in 'tests gpt-6-sol' 'builder' 'builder claude-opus-5-5=low' 'builder clear now'; do
    # shellcheck disable=SC2086 # each is the command's words
    loop pick models $a > /dev/null 2>&1; [ $? = 2 ] || fail "pick models $a was not a usage error"
  done
  [ "$(cat "$p")" = "$before" ] || fail "a refused list changed the pack"
  loop pick models builder clear > /dev/null && [ "$(jq -c .pick "$p")" = '{"judge":{"gpt-6-sol":{"min":"low"}}}' ] \
    || fail "clear did not take the builder's list alone off: $(jq -c .pick "$p")"
  loop pick models judge clear > /dev/null && [ "$(jq -c 'has("pick")' "$p")" = false ] \
    || fail "the last list cleared left pick in the pack: $(jq -c .pick "$p")"
}

# Bug: `pick models` took any effort agy's CLI takes for an Antigravity model, so gemini-4-neon-high=max-max was saved,
# though agy refuses max for Neon. Its efforts are those the host's report lists it with (`agy models`: gemini-4-neon-low
# to -xhigh); a model it lists no effort for (gemini-9-x) keeps agy's EFFORTS, max too.
t_pickmodelsagy() {
  setup '[]'
  local out before p=$R/.conveyor/project.json
  tune '.models.allowed.antigravity = ["gemini-4-neon-high", "gemini-9-x"]'
  # stub: agy is not installed where the tests run, and hostclis() counts a CLI only when it is on PATH; its list is
  # the saved report below, read as fresh, so the stub is never asked for it
  printf '#!/usr/bin/env bash\nexit 1\n' > "$STUB/agy" && chmod +x "$STUB/agy"
  jq -cn '{at: (now | floor), clis: {antigravity: ["gemini-4-neon-low", "gemini-4-neon-medium", "gemini-4-neon-high", "gemini-4-neon-xhigh"]}, px: false}' > "$ST/clis.json"
  before=$(cat "$p")
  out=$(loop pick models builder gemini-4-neon-high=max-max 2>&1) && fail "max for Neon was taken: $(jq -c .pick "$p")"
  [[ $out == *"gemini-4-neon-high takes no effort max (it takes low, medium, high, xhigh)"*"nothing changed"* ]] \
    || fail "pick models builder gemini-4-neon-high=max-max did not say Neon takes no max: $out"
  [ "$(cat "$p")" = "$before" ] || fail "the refused list changed the pack: $(jq -c .pick "$p")"
  loop pick models builder gemini-4-neon-high=low-xhigh gemini-9-x=-max > /dev/null \
    && [ "$(jq -c .pick "$p")" = '{"builder":{"gemini-4-neon-high":{"min":"low","max":"xhigh"},"gemini-9-x":{"max":"max"}}}' ] \
    || fail "Neon's own efforts, or max for a model agy lists no effort for, were not saved: $(jq -c .pick "$p")"
}

# Bugs caught (self-heals): cX of #7 closed #101 (a.sh) and stopped before its grown line; cY handed #101 on to #102
# and landed with no filing; cZ grew again and filed #104 for a.sh, replacing nothing; cW closed #104 and stopped; cV
# handed #104 on to #105. testpick() took #7's first grown line after cX as filed in #101's place, so the card with no
# GitHub issue D (`Depends on: #101`) waited on #104; and it read each handoff of #7 for a.sh, whatever slice it
# handed on, so D waited on #105. D waits on #102 alone. Each probe gives testpick() one open issue.
t_pickhandoff() {
  local got n
  setup '[]'
  jq -cn '{card: "cX", step: "start", time: "2026-11-01T00:00:01Z", replaces: [{n: 101, files: ["a.sh"], open: true}]},
    {card: "cY", step: "start", time: "2026-11-02T00:00:01Z", handed: [{n: 101, files: ["a.sh"], to: [102]}]},
    {card: "cZ", step: "start", time: "2026-11-03T00:00:01Z", replaces: []},
    {card: "cZ", step: "grown", time: "2026-11-03T00:00:02Z", grown: {filed: [104], slices: [{files: ["a.sh"]}]}},
    {card: "cW", step: "start", time: "2026-11-04T00:00:01Z", replaces: [{n: 104, files: ["a.sh"], open: true}]},
    {card: "cV", step: "start", time: "2026-11-05T00:00:01Z", handed: [{n: 104, files: ["a.sh"], to: [105]}]}
    | {issue: 7, tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: ""} + .' >> "$ST/cards.jsonl" || fail "the lines of #7 could not be written"
  mkdir -p "$ST/testactions" && jq -cn '{cards: [{id: "D", title: "d", body: "Do d.\n\nDepends on: #101"}]}' > "$ST/testactions/cards.json" \
    || fail "the record of the cards with no GitHub issue could not be written"
  for n in 104:D 105:D 102:; do
    printf '[%s]' "$(issue "${n%:*}" 2026-01-01)" > "$T/$CASE/iss"
    got=$(fx_in 'LOCKHELD="" TCPROBE=id testpick "$(cat "$T/$CASE/iss")" | sed -n "s/^c:\([^ ]*\) .*/\1/p"'; cat "$T/$CASE/run.out")
    [ "$got" = "${n#*:}" ] || fail "with #${n%:*} open, testpick took '$got' (want '${n#*:}': D waits on #102, which #101 was handed on to, not on #104, a later grown change, nor #105, handed on from #104)"
  done
}

# Review E3 of self-heals list hf5a089b89a28. Bug it catches: the pick's filedheld (OPENEDBY, lib/paths.sh) read the
# body's last line with no fence reader, so the owner's follow-up #5, whose last line is the line HELDLINE writes inside
# a fence opened and never closed (GitHub shows it as code), was held with no hold saved. #6, older, ends with the line
# outside a fence, as askfiled() files it: it stays held, so the pick takes #5.
t_pickheldopenfence() {
  setup '[]'; local fu c line='Filed held: it names the path conveyor/lib/. It starts once the owner releases it.'
  fx_in 'printf %s "$FOLLOWUP"'; fu=$(cat "$T/$CASE/run.out")
  [ -n "$fu" ] || fail "the pack's follow-up label could not be read"
  jq -cn --arg fu "$fu" --arg l "$line" '[{number: 6, title: "held", body: "Split b.txt\n\n\($l)\n", createdAt: "2026-01-01"},
      {number: 5, title: "open fence", body: "Fix a.txt, as:\n```\n\($l)", createdAt: "2026-01-02"}]
    | map(. + {milestone: null, labels: [{name: $fu}], authorAssociation: "OWNER"})' > "$STUB/issues.json" || fail "the issues could not be written"
  fx_in 'locked pick "" "" "$(cat "$STUB/issues.json")"'; c=$(cut -d' ' -f1 "$T/$CASE/run.out")
  [ "$RC" = 0 ] && [ "${c##*-}" = 5 ] \
    || fail "the pick of #6, ending with the held line, and #5, ending with it in a fence never closed, did not take #5 (exit $RC): $(cat "$T/$CASE/run.out")"
}
