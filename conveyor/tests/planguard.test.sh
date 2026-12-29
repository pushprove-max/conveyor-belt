#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 240
# Engine cases: the guards of the planner (lib/planrun.sh), called in the engine with no planning run: the plans folder
# kept to its owner (plancmd()), what a stop prints (planstop()), the reads made while a decision is saved (prvput()),
# the seat a start checks once (planstart()), the cap of a Codex run read while its output is quiet (planwatch()) and
# the mockup field of a talk line (planline()), a run's end whose save fails (planfinish()) and the reason a draft
# turn is given after a draft that failed a check of its filing (plango()).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/planfile.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/plan.sh"

# A filed plan must not give its copy any approval, filed issues, spending or run files.
t_plancopy() {
  local d rev id dst shot
  pf_setup
  d=$ST/plans/$PFID
  # Duplicate dropped the reference issue and screenshot needed for later turns.
  jq '. + {issueRepo:"example/project", issueNum:17, issueTitle:"Layout", description:"Move the menu"}' \
    "$d/plan.json" > "$d/linked" && mv "$d/linked" "$d/plan.json" || fail "link setup failed"
  printf '\211PNG\r\n\032\n' > "$T/$CASE/image"
  shot=$(loop plan shots add "$PFID" screen "$T/$CASE/image") || fail "PNG upload failed"
  rev=$(jq .planRev "$d/plan.json")
  mkdir "$d/filing" "$d/runs"
  echo '{"state":"done","issues":[{"number":42}]}' > "$d/filing/journal.json"
  echo '{"kind":"start"}' > "$d/events.jsonl"
  echo '{"role":"user","text":"Brief","run":1}' > "$d/messages.jsonl"
  printf 'New' | loop plan copy "$PFID" --rev "$rev" - && fail "copied without an answer"
  echo '{"role":"assistant","text":"Reply","run":1}' >> "$d/messages.jsonl"
  printf 'New' | loop plan copy "$PFID" --rev 0 - && fail "copied a newer revision"
  jq '.state = "failed"' "$d/plan.json" > "$d/failed"
  mv "$d/plan.json" "$d/done"
  mv "$d/failed" "$d/plan.json"
  printf 'New' | loop plan copy "$PFID" --rev "$rev" - && fail "old reply hid a failed turn"
  mv "$d/done" "$d/plan.json"
  ln -s "$d/plan.json" "$d/artifacts/mockup/link"
  printf 'New' | loop plan copy "$PFID" --rev "$rev" - && fail "copied a link"
  unlink "$d/artifacts/mockup/link"
  # Legacy annotations must neither block a copy nor appear in the new plan.
  echo '[{"x":1}]' > "$d/pins.json"
  id=$(printf ' New ' | loop plan copy "$PFID" --rev "$rev" -) || fail "filed plan refused"
  ! compgen -G "$ST/plans/.copy.*" >/dev/null || fail "copy left a private staging directory behind"
  dst=$ST/plans/$id
  jq -e --arg shot "$shot" --arg path "$dst/attachments/$shot.png" '
    .issueRepo == "example/project" and .issueNum == 17 and .issueTitle == "Layout" and .description == "Move the menu"
    and .shots == [{id:$shot, name:"screen", path:$path}]' "$dst/plan.json" >/dev/null \
    && cmp "$d/attachments/$shot.png" "$dst/attachments/$shot.png" || fail "copy lost its linked issue or screenshot"
  loop plan list | jq -e --arg id "$id" 'length == 2 and (map(select(.id == $id))[0] |
    .name == "New" and .title == "Brief" and .planRev == 1 and .spent == 0 and .state == "done"
    and .saved.mockup and (has("pins") | not) and .filing == null and .round == null and .batch == null)' >/dev/null \
    || fail "copy lost its title or context, or carried over filed work"
  [[ ! -e $dst/pins.json && ! -e $dst/events.jsonl && ! -e $dst/runs && ! -e $dst/artifacts/decision/plan && ! -e $dst/artifacts/decision/batch ]] \
    || fail "copy kept events, runs or draft artifacts"
  cmp "$d/artifacts/mockup/ui" "$dst/artifacts/mockup/ui" || fail "mockup changed"
}

# A pick on the copy must leave the original alone and its next reply must follow the copied talk.
t_plancopyturn() {
  local id=0123456789ab d copy
  pl_setup
  d=$ST/plans/$id
  mkdir -p "$d/artifacts/decision"
  jq -cn --arg id "$id" '{id:$id, planRev:4, state:"done", run:3, cli:"claude", model:"claude-sonnet-5-5", effort:"high", planusd:5}' > "$d/plan.json"
  echo '{"run":3,"role":"assistant","text":"Earlier reply"}' > "$d/messages.jsonl"
  echo '{"id":"D2","title":"Placement","chosen":"A","options":[{"id":"A","name":"Above"},{"id":"B","name":"Menu"}]}' > "$d/artifacts/decision/D2"
  copy=$(printf 'Another' | loop plan copy "$id" --rev 4 -) || fail "copy refused"
  loop plan pick "$copy" D2 B --rev 1 || fail "copy pick refused"
  jq -e '.chosen == "A"' "$d/artifacts/decision/D2" >/dev/null || fail "source pick changed"
  printf 'Continue' | loop plan step "$copy" - || fail "copy could not continue"
  # Only the detached runner writes the reply and the prompt that reached the planner.
  pl_wait "$copy" 'done'
  grep -q 'Earlier reply' "$STUB/pl-prompt" && jq -se 'map(.run) == [3,4,4] and last.role == "assistant"' \
    "$ST/plans/$copy/messages.jsonl" >/dev/null || fail "reply did not follow the copied talk"
}

# A review can start without changing the revision the owner saw. Trash must also keep the ledger and block steps.
t_plantrash() {
  local d rev
  pf_setup
  d=$ST/plans/$PFID
  printf '{"plan":"%s","usd":0.32}\n' "$PFID" >> "$ST/plans/spend.jsonl"
  rev=$(loop plan list | jq -er '.[0].planRev') || fail "no active plan"
  loop plan delete "$PFID" --rev "$((rev - 1))" && fail "stale delete accepted"
  printf '{"state":"running","round":1,"pid":%s}\n' "$$" > "$d/reviews/1/round.json"
  loop plan delete "$PFID" --rev "$rev" && fail "deleted during review"
  pf_round '[]'
  mkdir -p "$d/filing"
  printf '{"state":"stopped","issues":[]}\n' > "$d/filing/journal.json"
  loop plan delete "$PFID" --rev "$rev" && fail "hid an unfinished filing"
  printf '{"state":"done","issues":[]}\n' > "$d/filing/journal.json"
  loop plan delete "$PFID" --rev "$rev" || fail "delete refused"
  [ "$(loop plan list)" = '[]' ] || fail "Trash in default list"
  loop plan list --all | jq -e --argjson rev "$rev" '.[0] | (.deletedAt | fromdateiso8601) and .planRev == $rev+1 and .spent == 0.32' >/dev/null || fail "lost Trash record"
  printf 'Continue' | loop plan step "$PFID" - > "$T/$CASE/step" 2>&1 && fail "stepped in Trash"
  grep -q 'in Trash' "$T/$CASE/step" || fail "step failed for another reason"
  loop plan restore "$PFID" --rev "$rev" && fail "stale restore accepted"
  loop plan restore "$PFID" --rev "$((rev + 1))" || fail "restore refused"
  loop plan list | jq -e --arg id "$PFID" --argjson rev "$rev" '.[0] | .id == $id and .deletedAt == null and .planRev == $rev+2 and .spent == 0.32' >/dev/null || fail "restore lost identity or cost"
}

# A rename must not rewrite the brief, invalidate the review, or touch the record on refusal or a repeat.
t_planrename() {
  local f rev name bad
  pf_setup
  f=$ST/plans/$PFID/plan.json
  rev=$(jq .planRev "$f")
  printf '{"role":"user","text":"Original brief"}\n' > "$ST/plans/$PFID/messages.jsonl"
  printf -v name '🐈%.0s' {1..80}
  printf '  %s  ' "$name" | loop plan rename "$PFID" --rev "$rev" - || fail "80 characters refused"
  loop plan list | jq -e --arg name "$name" --argjson rev "$rev" '.[0] | .name == $name and .title == "Plan"
    and .planRev == ($rev + 1) and .saved.review and .batchFresh' >/dev/null \
    && [ "$(jq -r .text "$ST/plans/$PFID/messages.jsonl")" = 'Original brief' ] || fail "rename changed the brief or review"
  cat "$f" > "$T/$CASE/before"
  printf 'new' | loop plan rename "$PFID" --rev "$rev" - && fail "stale rename accepted"
  for bad in "${name}a" $'line\n' $'a\tb' ' '; do
    printf '%s' "$bad" | loop plan rename "$PFID" --rev "$((rev + 1))" - && fail "invalid name accepted: $bad"
  done
  printf '%s' "$name" | loop plan rename "$PFID" --rev "$((rev + 1))" - || fail "same name refused"
  printf '{"state":"running"}\n' > "$ST/plans/$PFID/reviews/1/round.json"
  printf 'busy' | loop plan rename "$PFID" --rev "$((rev + 1))" - && fail "renamed during review"
  cmp "$f" "$T/$CASE/before" || fail "refusal or repeat changed plan.json"
}

# Self-heals entry h1c90c1ed1371 (review E1). Bug it catches: a plans folder made before the fix with the umask 0002
# (mode 775) stayed open after it: `plan list`, a plan command that writes nothing, left another user of the host able
# to read the talks, and one of the group able to change plan.json and spend.jsonl. Self-heals entry h847470531716
# (review E1): with the plans folder alone closed, a user who had opened an older plan's folder (mode 775) before kept
# reading its talk, and editing its record, through that handle: each folder under it is closed too.
t_planlistprivate() {
  setup '[]'
  # shellcheck disable=SC2016 # expanded where fx_in runs it
  fx_in '. "$HERE/lib/planrun.sh" && mkdir -p "$PLANS/p1/artifacts" && chmod 775 "$PLANS" "$PLANS/p1" "$PLANS/p1/artifacts" && umask 0002 \
    && plancmd list && for f in "$PLANS" "$PLANS/p1" "$PLANS/p1/artifacts"; do p_owner "$f"; done'
  [ "$RC" = 0 ] && [ "$(tail -n 3 "$T/$CASE/run.out" | cut -d ' ' -f 3 | sort -u)" = 700 ] \
    || fail "plan list left an older plans folder, or a folder of a plan, open to others (exit $RC): $(cat "$T/$CASE/run.out")"
}
# Self-heals entry h661005c2a85d. Bug it catches: plan list closed only the folders under the plans folder, so a hard
# link from outside it to spend.jsonl, made mode 664 under the umask 0002, kept the group's write through that link.
t_planlistlinked() {
  setup '[]'
  # shellcheck disable=SC2016 # expanded where fx_in runs it
  fx_in '. "$HERE/lib/planrun.sh" && mkdir -p "$PLANS" && : > "$PLANS/spend.jsonl" && chmod 664 "$PLANS/spend.jsonl" \
    && ln "$PLANS/spend.jsonl" "$T/$CASE/link" && umask 0002 && plancmd list > /dev/null && p_owner "$T/$CASE/link"'
  [ "$RC" = 0 ] && [ "$(tail -n 1 "$T/$CASE/run.out" | cut -d " " -f 3)" = 600 ] \
    || fail "plan list left the ledger open to the group through a hard link from outside the plans folder (exit $RC): $(cat "$T/$CASE/run.out")"
}

# Self-heals entry h22252d6e6175 (review E4). Bug it catches: plan stop read the record after it let go of the plan's
# lock, so a resume that started run 2 in that gap made it print that run 1 "ended running before the stop reached
# it", though the stop ended run 1. The resume is put in that gap: run 2 starts as soon as the stop has ended run 1.
t_planstopnext() {
  setup '[]'
  # shellcheck disable=SC2016 # expanded where fx_in runs it
  fx_in '. "$HERE/lib/planrun.sh" && . "$HERE/lib/planreview.sh" || exit 1
    mkdir -p "$PLANS/p1/runs" && : > "$PLANS/p1/runs/1.out" && : > "$PLANS/p1/messages.jsonl" || exit 1
    jq -cn "{id: \"p1\", planRev: 1, cli: \"claude\", model: \"claude-sonnet-5-5\", effort: \"high\", planusd: 5, state: \"running\", run: 1, pid: null, pstart: null}" \
      > "$PLANS/p1/plan.json" || exit 1
    eval "$(declare -f planfinish | sed "1s/planfinish/planfinish0/")"
    planfinish() { planfinish0 "$@" && plansave p1 ". + {state: \"running\", run: 2}"; }
    planstop p1'
  [ "$RC" = 0 ] && grep -qx 'conveyor: plan p1: run 1 stopped' "$T/$CASE/run.out" \
    || fail "plan stop did not say it stopped run 1 when run 2 started after it (exit $RC): $(cat "$T/$CASE/run.out")"
}

# Self-heals entries h4ca4b89da8ef, h606dc43c364d, h0da3d38f8dbb and h0663db7163bf. Bug it catches: prvput() wrote a
# decision first to <name>.<pid> beside it, so a plan list or a run's prompt read then (neither takes the plan's lock)
# showed that file as one more decision, or a half-written one. The reads are made between the write and its rename,
# the list through `plan list` (plancmd()) whole. Review E1: that list closed the plans folder with `chmod -R`, which
# failed on a file renamed away while it ran, so the list was refused before it read a decision. Here a plan's filing
# folder goes after the list found it open and before it closes it, as a filing that is refused removes its folder.
# A `chmod -R` cannot be paused inside its walk, so the wrapper gives a recursive call the gone folder too, as that
# walk would have listed it before it went (review E5: with the folder gone before the call, `chmod -R` passed).
t_planputtemp() {
  setup '[]'
  # shellcheck disable=SC2016 # expanded where fx_in runs it
  fx_in '. "$HERE/lib/planrun.sh" && . "$HERE/lib/planreview.sh" || exit 1
    mkdir -p "$PLANS/p1/artifacts/decision" "$PLANS/p1/filing" && echo "{\"id\": \"old\", \"title\": \"t\", \"options\": [{\"id\": \"A\", \"name\": \"a\"}, {\"id\": \"B\", \"name\": \"b\"}]}" > "$PLANS/p1/artifacts/decision/d1" \
      && : > "$PLANS/p1/messages.jsonl" && command chmod 775 "$PLANS/p1/filing" || exit 1
    jq -cn "{id: \"p1\", planRev: 1, cli: \"claude\", model: \"claude-sonnet-5-5\", effort: \"high\", planusd: 5, state: \"done\", run: 1, created: \"2026-01-01T00:00:00Z\"}" \
      > "$PLANS/p1/plan.json" || exit 1
    chmod() { local a=("$@"); [[ " $* " != *" -R "* ]] || a+=("$PLANS/p1/filing"); rm -rf "$PLANS/p1/filing"; command chmod "${a[@]}"; }
    mv() { [ -n "${seen:-}" ] || { seen=1; plancmd list | jq -c ".[] | {decisions, decisionNames}"; planprompt p1 "" "" "$CARDS/plans/p1.1" | grep "^### "; }; command mv "$@"; }
    prvput p1 decision d1 "{\"id\": \"new\", \"title\": \"t\", \"options\": [{\"id\": \"A\", \"name\": \"a\"}, {\"id\": \"B\", \"name\": \"b\"}]}"'
  # Each decision has the whole form: plan list gives null for one that has not (plandecisions()).
  [ "$RC" = 0 ] && grep -qxF '{"decisions":[{"id":"old","title":"t","options":[{"id":"A","name":"a"},{"id":"B","name":"b"}]}],"decisionNames":["d1"]}' "$T/$CASE/run.out" \
    && [ "$(grep -c '^### ' "$T/$CASE/run.out")" = 1 ] \
    || fail "a read made while a decision was being saved saw its unfinished file, or plan list failed (exit $RC): $(cat "$T/$CASE/run.out")"
}

# Reviews E2 and E4. Bug it catches: plan start checked the seat, saved the plan's record, and plango() checked the
# seat again; when that second check failed (agy's list of models timed out) the command printed no id but left the
# plan, at the state new with no turn, in `plan list`, and removing it made a Board refresh at that moment fail. Here a
# second check fails: the start must make none, and start its first turn.
t_planstartonce() {
  setup '[]'
  # shellcheck disable=SC2016 # expanded where fx_in runs it
  fx_in '. "$HERE/lib/planrun.sh" && . "$HERE/lib/planreview.sh" || exit 1
    echo "plan this" > "$T/$CASE/msg"
    planseat() { [ ! -e "$T/$CASE/seen" ] || { plandie "agy list failed; nothing started"; return; }; : > "$T/$CASE/seen"; }
    planrun() { :; }
    planstart --cli antigravity --model gemini-4-neon --effort high "$T/$CASE/msg"; echo "rc=$?"
    plancmd list | jq -c "map(.state)"'
  grep -qx 'rc=0' "$T/$CASE/run.out" && [ "$(tail -n 1 "$T/$CASE/run.out")" = '["running"]' ] \
    || fail "plan start checked the seat a second time after it saved the record (wanted rc=0 and one running plan): $(cat "$T/$CASE/run.out")"
}

# Self-heals entry hcf8ad1966c2f (review E2). Bug it catches: a Codex run whose session file's running total passed
# the cap went on while its output was quiet: planwatch() read that file only when a new output line came. Here the
# run's output holds its thread already, its session file holds 1000000 input tokens (over a $0.5 cap) and no line
# comes: the output is a FIFO the case holds open. The runner planwatch() ends at the cap is a subshell waiting up to
# 20 seconds on a FIFO no one writes; with the bug it ends by itself, uncut (exit 142, not 143 of the TERM).
t_planwatchquiet() {
  setup '[]'
  # shellcheck disable=SC2016 # expanded where fx_in runs it
  fx_in '. "$HERE/lib/planrun.sh" || exit 1
    export CODEX_HOME=$T/$CASE/codex-home; PLANTICK=0.2
    mkdir -p "$PLANS/p1/runs" "$CODEX_HOME/sessions/2026" && mkfifo "$T/$CASE/cli" "$T/$CASE/runner" || exit 1
    echo "{\"type\": \"thread.started\", \"thread_id\": \"th-quiet\"}" > "$PLANS/p1/runs/1.out"
    jq -cn "{type: \"event_msg\", payload: {type: \"token_count\", info: {total_token_usage: {input_tokens: 1000000, cached_input_tokens: 0, output_tokens: 10}}}}" \
      > "$CODEX_HOME/sessions/2026/rollout-2026-01-01T00-00-00-th-quiet.jsonl" || exit 1
    ( read -r -t 20 _ <> "$T/$CASE/runner" ) & r=$!
    exec {w}<> "$T/$CASE/cli"
    planwatch p1 1 codex gpt-6.1-sol low 0.5 "$r" < "$T/$CASE/cli" {w}>&- & pw=$!
    wait "$r"; echo "runner=$?"
    exec {w}>&-; wait "$pw"
    [ ! -e "$PLANS/p1/runs/1.cap" ] || echo capped'
  grep -qx 'runner=143' "$T/$CASE/run.out" && grep -qx capped "$T/$CASE/run.out" \
    || fail "the quiet Codex run was not ended at the cap: $(cat "$T/$CASE/run.out")"
}

# Issue 3217, reviews E1 to E4. Bugs it catches, in the decision blocks of one answer (plandecsave()): block 1 of the
# id D-01, saved as decision/d1 by `plan artifact`, made decision/D-01 beside it, and lost the owner's chosen B; block
# 2's id, batch and a line end, passed a regex's $ and named the filing's batch once the shell cut the line end; block
# 3's Batch is batch on a volume that ignores case; block 4's comparison of null was saved, though the Board reads it
# as no decision; block 5's D1 is the file d1 on such a volume, though d1 holds D-01; a decision block quoted in a
# four-backtick fence, an example, was saved; and block 6, with no closing line, was saved.
t_plandecshapes() {
  local b='```decision' e='```' i
  setup '[]'
  { printf '%s\n' "$b"; jq -cn '{id: "D-01", title: "Store", options: [{id: "A", name: "a"}, {id: "B", name: "b"}, {id: "C", name: "c"}]}'; printf '%s\n' "$e"
    for i in $'batch\n' Batch cmp D1; do
      printf '%s\n' "$b"; jq -cn --arg i "$i" '{id: $i, title: "T", options: [{id: "A", name: "a"}, {id: "B", name: "b"}]} + if $i == "cmp" then {comparison: null} else {} end'; printf '%s\n' "$e"
    done
    printf '````md\n%s\n{"id": "ex", "title": "T", "options": [{"id": "A", "name": "a"}, {"id": "B", "name": "b"}]}\n%s\n````\n' "$b" "$e"
    printf '%s\n{"id": "open", "title": "T", "options": [{"id": "A", "name": "a"}, {"id": "B", "name": "b"}]}\n' "$b"
  } > "$T/$CASE/answer" || fail "the answer could not be written"
  # shellcheck disable=SC2016 # expanded where fx_in runs it
  fx_in '. "$HERE/lib/issueform.sh" && . "$HERE/lib/planrun.sh" && . "$HERE/lib/planreview.sh" || exit 1
    mkdir -p "$PLANS/p1/artifacts/decision" && : > "$PLANS/p1/messages.jsonl" || exit 1
    jq -cn "{id: \"D-01\", title: \"Old\", options: [{id: \"A\", name: \"a\"}, {id: \"B\", name: \"b\"}], chosen: \"B\"}" > "$PLANS/p1/artifacts/decision/d1" || exit 1
    jq -cn "{id: \"p1\", planRev: 1, cli: \"claude\", model: \"claude-sonnet-5-5\", effort: \"high\", planusd: 5, state: \"running\", run: 1, created: \"2026-01-01T00:00:00Z\"}" \
      > "$PLANS/p1/plan.json" || exit 1
    plandecsave p1 1 "$(<"$T/$CASE/answer")"; echo "rc=$?"
    ls "$PLANS/p1/artifacts/decision"
    jq -c "{id, n: (.options | length), chosen}" "$PLANS/p1/artifacts/decision/d1"
    jq -r "select(.role == \"note\") | .text" "$PLANS/p1/messages.jsonl"'
  [ "$(cat "$T/$CASE/run.out")" = 'rc=0
d1
{"id":"D-01","n":3,"chosen":"B"}
decision block 2 not saved: its id is not 1 to 64 letters, digits, dots, dashes and underscores that start with a letter or digit
decision block 3 not saved: its id may not be Batch
decision block 4 not saved: its comparison is not rows of a label and one cell for each option
decision block 5 not saved: its id names the file of another decision
decision block 6 not saved: it has no closing line of three backticks' ] \
    || fail "plandecsave of the answer in $T/$CASE/answer did not replace d1 alone, keeping chosen B, with a note for each bad block: $(cat "$T/$CASE/run.out")"
}
# Self-heals entry haf7f9f6346bb. Bug it catches: plandecfile() read a saved decision a line at a time, so D-01 saved
# by `plan artifact` as pretty-printed JSON under decision/d1, chosen B, had no id: a turn that updated D-01 made
# decision/D-01 beside it, without the owner's choice. The block must replace d1 and keep chosen B.
t_plandecpretty() {
  local b='```decision' e='```'
  setup '[]'
  { printf '%s\n' "$b"; jq -cn '{id: "D-01", title: "Store", options: [{id: "A", name: "a"}, {id: "B", name: "b"}, {id: "C", name: "c"}]}'; printf '%s\n' "$e"; } \
    > "$T/$CASE/answer" || fail "the answer could not be written"
  # shellcheck disable=SC2016 # expanded where fx_in runs it
  fx_in '. "$HERE/lib/issueform.sh" && . "$HERE/lib/planrun.sh" && . "$HERE/lib/planreview.sh" || exit 1
    mkdir -p "$PLANS/p1/artifacts/decision" && : > "$PLANS/p1/messages.jsonl" || exit 1
    jq -n "{id: \"D-01\", title: \"Old\", options: [{id: \"A\", name: \"a\"}, {id: \"B\", name: \"b\"}], chosen: \"B\"}" > "$PLANS/p1/artifacts/decision/d1" || exit 1
    jq -cn "{id: \"p1\", planRev: 1, cli: \"claude\", model: \"claude-sonnet-5-5\", effort: \"high\", planusd: 5, state: \"running\", run: 1, created: \"2026-01-01T00:00:00Z\"}" \
      > "$PLANS/p1/plan.json" || exit 1
    plandecsave p1 1 "$(<"$T/$CASE/answer")"; echo "rc=$?"
    ls "$PLANS/p1/artifacts/decision"
    jq -c "{id, n: (.options | length), chosen}" "$PLANS/p1/artifacts/decision/d1"'
  [ "$(cat "$T/$CASE/run.out")" = 'rc=0
d1
{"id":"D-01","n":3,"chosen":"B"}' ] \
    || fail "plandecsave of D-01 did not replace d1, saved over several lines, keeping chosen B: $(cat "$T/$CASE/run.out")"
}
# Self-heals entry h4aeda36a9418. Bug it catches: a draft's runner read the plan's artifacts for its prompt after it
# made its worktree, outside the lock under which plango() hashed them (draftFrom.of), so mockup v1 replaced while the
# worktree was made, then put back, reached the planner, and the batch drafted from it still read as fresh. The
# replacement is made by the real writer, `plan artifact` (prvartifact(), which takes the plan's lock), started while
# plango() holds that lock (at its start event), so it writes the moment the lock is let go; the runner waits for that
# write before its first step. A prompt read anywhere in the runner, or anywhere outside plango()'s lock, gets the
# replacement; the planner (planexec()) must be given the v1 of the start, and the prompt file is gone once the run ends.
t_plandraftprompt() {
  setup '[]'
  # shellcheck disable=SC2016 # expanded where fx_in runs it
  fx_in '. "$HERE/lib/issueform.sh" && . "$HERE/lib/planrun.sh" && . "$HERE/lib/planreview.sh" || exit 1
    kd=$T/$CASE; mkdir -p "$PLANS/p1/artifacts/decision" "$PLANS/p1/artifacts/mockup" && : > "$PLANS/p1/messages.jsonl" || exit 1
    jq -cn "{id: \"D-01\", title: \"Store\", options: [{id: \"A\", name: \"a\"}, {id: \"B\", name: \"b\"}], chosen: \"A\"}" > "$PLANS/p1/artifacts/decision/d1" \
      && echo "<p>first</p>" > "$PLANS/p1/artifacts/mockup/v1" || exit 1
    jq -cn "{id: \"p1\", planRev: 1, cli: \"claude\", model: \"claude-sonnet-5-5\", effort: \"high\", planusd: 5, state: \"done\", run: 0, pid: null, pstart: null, created: \"2026-01-01T00:00:00Z\"}" \
      > "$PLANS/p1/plan.json" || exit 1
    echo "<p>second</p>" > "$kd/second" && mkfifo "$kd/wrote" && exec {wf}<>"$kd/wrote" || exit 1
    # The writer holds no lock descriptor of plango(), as the runner holds none: it waits on the lock itself.
    eval "$(declare -f planevent | sed "1s/planevent/planevent0/")"
    planevent() { [ -e "$kd/asked" ] || { : > "$kd/asked"; ( prvartifact p1 mockup v1 "$kd/second" > /dev/null; echo "wrote $?" >&"$wf" ) {PIX}>&- {PLK}>&- 8>&- & }; planevent0 "$@"; }
    eval "$(declare -f planrun | sed "1s/planrun/planrun0/")"
    planrun() { read -t 60 -r -u "$wf" x && echo "$x" > "$kd/w" || return 1; planrun0 "$@"; }
    planexec() { cat > "$kd/fed"; }
    # The runner lives on after plango() returns: the case waits on its end (planfinish(), its last step), not on a poll.
    mkfifo "$kd/end" && exec {ef}<>"$kd/end" || exit 1; eval "$(declare -f planfinish | sed "1s/planfinish/planfinish0/")"
    planfinish() { planfinish0 "$@"; echo end >&"$ef"; }
    planlocked p1 plango p1 "$PLANDRAFT" draft seated || exit 7
    read -t 60 -r -u "$ef" _ || exit 8
    grep -c "<p>first</p>" "$kd/fed"; grep -c "<p>second</p>" "$kd/fed"; cat "$kd/w" "$PLANS/p1/artifacts/mockup/v1"; ls "$PLANS/p1/runs"'
  [ "$RC" = 0 ] && [ "$(head -n 4 "$T/$CASE/run.out" | paste -sd ' ')" = '1 0 wrote 0 <p>second</p>' ] && ! grep -q '\.prompt$' "$T/$CASE/run.out" \
    || fail "the draft's planner was not given mockup v1 as it was when the draft started, plan artifact did not replace it before the runner went on, or its prompt file was left (exit $RC): $(cat "$T/$CASE/run.out")"
}
# Issue 3262. Bug it catches: a draft turn after a draft that failed a check of its filing got the same message and no
# reason, so the planner made the same fault again. Plan p1: `plan draft` (plancmd()) after such a draft, its reason of
# 739 characters: the turn's user line, and so its prompt, starts with the reason cut at 600, then the draft's message.
# The talk of p1 ends in an answer, as plan draft refuses a talk whose last line is the owner's; no command leaves one
# after a failed draft today, so the record is made here. Plan p2: `plan resume` of a draft that failed for another
# reason (its runner ended), its message the draft's message as it is now, adds no line and no such text. Plan p3
# (issue 3265, review E1): the same, but its stored message is the draft's message alone, as stored before the rules of
# form came with it: the resume adds a line that is the draft's message with the rules, so the planner gets them; bug:
# the resume sent the stored message, and the planner got no rules. The runner (planrun()) is a stand-in that does
# nothing, so the prompt plango() wrote stays for the case to read.
t_plandraftwhy() {
  setup '[]'
  # shellcheck disable=SC2016 # expanded where fx_in runs it
  fx_in '. "$HERE/lib/issueform.sh" && . "$HERE/lib/planrun.sh" && . "$HERE/lib/planreview.sh" || exit 1
    planrun() { :; }; planseat() { :; }
    p1=0000000000a1 p2=0000000000a2 p3=0000000000a3 p4=0000000000a4 w="the draft fails a check of its filing: $(printf "y%.0s" {1..700})"
    for p in "$p1" "$p2" "$p3" "$p4"; do
      mkdir -p "$PLANS/$p/artifacts/decision" "$PLANS/$p/artifacts/mockup" || exit 1
      jq -cn "{id: \"D-01\", title: \"Store\", options: [{id: \"A\", name: \"a\"}, {id: \"B\", name: \"b\"}], chosen: \"A\"}" > "$PLANS/$p/artifacts/decision/d1" \
        && echo "<p>page</p>" > "$PLANS/$p/artifacts/mockup/v1" || exit 1
    done
    jq -cn --arg w "$w" --arg p "$p1" "{id: \$p, planRev: 1, cli: \"claude\", model: \"claude-sonnet-5-5\", effort: \"high\", planusd: 5, state: \"failed\", run: 1, draftRun: 1, pid: null, pstart: null, reason: \$w, created: \"2026-01-01T00:00:00Z\"}" > "$PLANS/$p1/plan.json" \
      && jq -c --arg p "$p2" ". + {id: \$p, reason: \"its runner ended before the run did\"}" "$PLANS/$p1/plan.json" > "$PLANS/$p2/plan.json" \
      && jq -c --arg p "$p3" ". + {id: \$p}" "$PLANS/$p2/plan.json" > "$PLANS/$p3/plan.json" \
      && jq -c --arg p "$p4" ". + {id: \$p, reason: \"the answer has no plan block\"}" "$PLANS/$p1/plan.json" > "$PLANS/$p4/plan.json" || exit 1
    { planline 1 user "Start."; planline 1 assistant "Noted."; } > "$PLANS/$p1/messages.jsonl" && planline 1 user "$(plandraftmsg)" > "$PLANS/$p2/messages.jsonl" \
      && planline 1 user "$PLANDRAFT" > "$PLANS/$p3/messages.jsonl" && planline 1 user "$(plandraftmsg)" > "$PLANS/$p4/messages.jsonl" || exit 1
    plancmd draft "$p1" || exit 7
    plancmd resume "$p2" || exit 8
    plancmd resume "$p3" || exit 9
    plancmd resume "$p4" || exit 10
    x="Your last draft failed this check: ${w:0:600}. Write the plan and its issues again so that this check passes."
    jq -e --arg x "$x"$'\''\n\n'\''"$(plandraftmsg)" "select(.run == 2) | .role == \"user\" and .text == \$x" "$PLANS/$p1/messages.jsonl" > /dev/null && echo p1line
    a=$(grep -nF -m 1 "$x" "$PLANS/$p1/runs/2.$(jq -r .runId "$PLANS/$p1/plan.json").prompt" | cut -d : -f 1) b=$(grep -nF -m 1 "Write the plan and its issues from" "$PLANS/$p1/runs/2.$(jq -r .runId "$PLANS/$p1/plan.json").prompt" | cut -d : -f 1)
    [ -n "$a" ] && [ -n "$b" ] && [ "$a" -lt "$b" ] && echo p1prompt
    [ "$(wc -l < "$PLANS/$p2/messages.jsonl")" = 1 ] && [ -f "$PLANS/$p2/runs/2.$(jq -r .runId "$PLANS/$p2/plan.json").prompt" ] && ! grep -q "Your last draft failed" "$PLANS/$p2/runs/2.$(jq -r .runId "$PLANS/$p2/plan.json").prompt" && echo p2none
    [ "$(wc -l < "$PLANS/$p3/messages.jsonl")" = 2 ] && jq -e --arg x "$(plandraftmsg)" "select(.run == 2) | .role == \"user\" and .text == \$x" "$PLANS/$p3/messages.jsonl" > /dev/null \
      && grep -qF "$(head -n 1 "$PLANFORM")" "$PLANS/$p3/runs/2.$(jq -r .runId "$PLANS/$p3/plan.json").prompt" && echo p3form
    # Bug it catches (#3901): structural plandraftsave() reasons like "the answer has no plan block" were dropped on retry.
    x4="Your last draft failed this check: the answer has no plan block. Write the plan and its issues again so that this check passes."
    jq -e --arg x "$x4"$'\''\n\n'\''"$(plandraftmsg)" "select(.run == 2) | .role == \"user\" and .text == \$x" "$PLANS/$p4/messages.jsonl" > /dev/null \
      && grep -qF "$x4" "$PLANS/$p4/runs/2.$(jq -r .runId "$PLANS/$p4/plan.json").prompt" && echo p4fmt'
  [ "$RC" = 0 ] && [ "$(paste -sd ' ' "$T/$CASE/run.out")" = 'p1line p1prompt p2none p3form p4fmt' ] \
    || fail "plan draft after a failed filing check did not put its reason, cut at 600, before the draft's message in the turn's line and prompt, a resume after another failure got such text or a new line, or a resume of a draft stored without the rules of form was not sent them (exit $RC): $(cut -c 1-300 "$T/$CASE/run.out")"
}
# Issue 3265. Bug it catches: a draft turn started with no rules of form when their file (PLANFORM,
# lib/plan-issue-form.md) was missing or empty, so the planner met the filing checks one at a time. `plan draft`
# (plancmd()) with the file missing, then `plan resume` of the draft turn with the file empty: each must exit 2, say
# why, and start no run (the record's run stays 1, no runs folder).
t_plandraftnoform() {
  setup '[]'
  # shellcheck disable=SC2016 # expanded where fx_in runs it
  fx_in '. "$HERE/lib/issueform.sh" && . "$HERE/lib/planrun.sh" && . "$HERE/lib/planreview.sh" || exit 1
    planrun() { :; }; planseat() { :; }
    p=0000000000a1 kd=$T/$CASE; mkdir -p "$PLANS/$p/artifacts/decision" "$PLANS/$p/artifacts/mockup" || exit 1
    jq -cn "{id: \"D-01\", title: \"Store\", options: [{id: \"A\", name: \"a\"}, {id: \"B\", name: \"b\"}], chosen: \"A\"}" > "$PLANS/$p/artifacts/decision/d1" || exit 1
    jq -cn --arg p "$p" "{id: \$p, planRev: 1, cli: \"claude\", model: \"claude-sonnet-5-5\", effort: \"high\", planusd: 5, state: \"failed\", run: 1, draftRun: 1, pid: null, pstart: null, reason: \"x\", created: \"2026-01-01T00:00:00Z\"}" > "$PLANS/$p/plan.json" \
      && planline 1 user "Start." > "$PLANS/$p/messages.jsonl" || exit 1
    PLANFORM=$kd/none; plancmd draft "$p" 2> "$kd/e1"; echo "draft $?"
    printf "\n \n" > "$kd/empty" && PLANFORM=$kd/empty || exit 1
    plancmd resume "$p" 2> "$kd/e2"; echo "resume $?"
    jq -r .run "$PLANS/$p/plan.json"; [ -e "$PLANS/$p/runs" ] || echo noruns
    grep -qF "$kd/none, are missing or empty: install the plugin again" "$kd/e1" && echo "e1 said"
    grep -qF "$kd/empty, are missing or empty: install the plugin again" "$kd/e2" && echo "e2 said"'
  [ "$RC" = 0 ] && [ "$(paste -sd ' ' "$T/$CASE/run.out")" = 'draft 2 resume 2 1 noruns e1 said e2 said' ] \
    || fail "plan draft with the form file missing, or plan resume of a draft with it empty, did not exit 2 with the reason, or started a run (exit $RC): $(cat "$T/$CASE/run.out" "$T/$CASE/e1" "$T/$CASE/e2" 2>/dev/null)"
}

# Review follow-ups of 3217, F1 and F2. Bugs it catches (plandecsave()): an answer with a `<details>` HTML block or a
# code fence in a quote was refused whole by the strict fence reader, so its valid `store` block was not saved; and the
# stored decision/store, saved by `plan artifact` with a 140 KiB pros, went to jq as one argument, which Linux refuses
# over 128 KiB, so the save failed (planfinish() then wrote no end event). The quoted decision block is an example.
# Review E1: the fence reader imported `pylib` from the host project's folder first, so a host `pylib` with no
# `fences` failed the import and planfinish() ended before its end event. The run starts in such a folder, with
# PYTHONPATH on it too, and goes through planfinish(), the real caller, which must end the turn done.
t_plandecloose() {
  local b='```decision' e='```'
  setup '[]'
  { printf '<details>\n<summary>Notes</summary>\nSee below.\n</details>\n\n> %s\n> {"id": "ex", "title": "T", "options": [{"id": "A", "name": "a"}, {"id": "B", "name": "b"}]}\n> %s\n\n' "$b" "$e"
    printf '%s\n{"id": "store", "title": "Store", "options": [{"id": "A", "name": "a"}, {"id": "B", "name": "b"}]}\n%s\n' "$b" "$e"
  } > "$T/$CASE/answer" || fail "the answer could not be written"
  # shellcheck disable=SC2016 # expanded where fx_in runs it
  fx_in '. "$HERE/lib/issueform.sh" && . "$HERE/lib/planrun.sh" && . "$HERE/lib/planreview.sh" || exit 1
    mkdir -p "$PLANS/p1/artifacts/decision" "$PLANS/p1/runs" "$T/$CASE/host/pylib" && : > "$PLANS/p1/messages.jsonl" || exit 1
    : > "$T/$CASE/host/pylib/__init__.py" && echo "raise SystemExit(3)" > "$T/$CASE/host/fences.py" || exit 1
    jq -cn "{id: \"store\", title: \"Old\", options: [{id: \"A\", name: \"a\", pros: (\"x\" * 143360)}, {id: \"B\", name: \"b\"}], chosen: \"B\"}" \
      > "$PLANS/p1/artifacts/decision/store" || exit 1
    jq -cn "{id: \"p1\", planRev: 1, cli: \"claude\", model: \"claude-sonnet-5-5\", effort: \"high\", planusd: 5, state: \"running\", run: 1, created: \"2026-01-01T00:00:00Z\"}" \
      > "$PLANS/p1/plan.json" || exit 1
    jq -cn --rawfile a "$T/$CASE/answer" "{type: \"assistant\", message: {content: [{type: \"text\", text: \$a}]}}" > "$PLANS/p1/runs/1.out" || exit 1
    (cd "$T/$CASE/host" && PYTHONPATH=$PWD planfinish p1 1 done ""); echo "rc=$?"
    ls "$PLANS/p1/artifacts/decision"
    jq -c "{id, title, chosen}" "$PLANS/p1/artifacts/decision/store"
    jq -r "select(.role == \"note\") | .text" "$PLANS/p1/messages.jsonl"
    jq -c "select(.kind == \"end\") | {run, state}" "$PLANS/p1/events.jsonl"
    jq -r .state "$PLANS/p1/plan.json"'
  [ "$(cat "$T/$CASE/run.out")" = 'rc=0
store
{"id":"store","title":"Store","chosen":"B"}
{"run":1,"state":"done"}
done' ] \
    || fail "planfinish of the answer in $T/$CASE/answer, run from a host folder with its own pylib, did not replace the 140 KiB decision/store, keeping chosen B, with no note, and end run 1 done: $(head -c 2000 "$T/$CASE/run.out")"
}

# The engine's plan code loaded, and a plan 0123456789ab (state done) with the decisions D-01 and D-02, options A and
# B, D-01 saved with "chosen": null: the fixture of the plan pick cases below, written in the engine (prvput()).
# shellcheck disable=SC2016 # expanded where fx_in runs it
PGPICK='. "$HERE/lib/planrun.sh" && . "$HERE/lib/planreview.sh" && . "$HERE/commands/plan-file.sh" && planhome || exit 1
  p=0123456789ab; mkdir -p "$PLANS/$p" || exit 1
  jq -cn "{id: \"$p\", planRev: 0, cli: \"claude\", model: \"claude-sonnet-5-5\", effort: \"high\", planusd: 5, state: \"done\", run: 1, pid: null, pstart: null}" > "$PLANS/$p/plan.json" || exit 1
  for d in D-01 D-02; do
    prvput "$p" decision "$d" "$(jq -cn --arg d "$d" "{id: \$d, title: \"Store\", options: [{id: \"A\", name: \"Files\"}, {id: \"B\", name: \"SQLite\"}]} + if \$d == \"D-01\" then {chosen: null} else {} end")" > /dev/null || exit 1
  done
'
# Review E1. Bug it catches: a pick of none on a decision saved with "chosen": null was taken as no change (its chosen
# read as ""), so the key stayed in the decision and the pick said nothing changed.
t_planpicknull() {
  setup '[]'
  # shellcheck disable=SC2016 # expanded where fx_in runs it
  fx_in "$PGPICK"'plancmd pick "$p" D-01 none > /dev/null && jq -e "has(\"chosen\") | not" "$PLANS/$p/artifacts/decision/D-01"'
  [ "$RC" = 0 ] || fail "plan pick D-01 none left the null chosen in D-01 (exit $RC): $(cat "$T/$CASE/run.out")"
}
# Reviews E2 and E5. Bug it catches: plan list read a plan with no lock, so a pick between its reads gave a planRev,
# a Decisions tick and decisions of different states, and a `plan pick --rev` made on that list wrote over the newer
# choice. With D-01 and D-02 chosen, plan list is paused between the tick's read and the decisions' read (planmockups()
# waits on a FIFO and does nothing else); there the index lock must be held, and the real `plan pick D-01 none`, a
# separate command, ends only after the list: the list is all of the state before the pick, and the pick is stored.
# Review F1 of 3218. Bug it catches: the list was let go as soon as the pick started, so a pick that took no lock
# most likely ran after the list and passed. Each flock call of the pick tries the lock first with -n; the first one
# refused (the list holds only the index lock, shared) writes `lock` to a FIFO before it waits, and the pick's end
# writes `end`: the list is let go only after the first line, which must be `lock`. A pick with no lock, or one that
# takes only the plan's own lock, is never refused and writes `end` first. The case holds k open read-write: a read
# that opened k again while the pick had not yet closed its `lock` write got no line, and its `end` then had no reader.
t_planpicklist() {
  setup '[]'
  # shellcheck disable=SC2016 # expanded where fx_in runs it
  fx_in "$PGPICK"'plancmd pick "$p" D-01 B > /dev/null && plancmd pick "$p" D-02 A > /dev/null || exit 1
    r=$(jq .planRev "$PLANS/$p/plan.json") && mkfifo "$T/$CASE/at" "$T/$CASE/go" "$T/$CASE/k" && exec {kr}<> "$T/$CASE/k" || exit 1
    eval "$(declare -f planmockups | sed "1s/planmockups/planmockups0/")"
    planmockups() { echo > "$T/$CASE/at"; read -r _ < "$T/$CASE/go"; planmockups0 "$@"; }
    planlist > "$T/$CASE/list" & l=$!
    read -r _ < "$T/$CASE/at"
    free=$(flock -n "$PLANS/index.lock" true && echo yes)
    (flock() { [ -z "${PGK:-}" ] && ! command flock -n "$@" && { PGK=1; echo lock > "$T/$CASE/k"; }; command flock "$@"; }
      plancmd pick "$p" D-01 none; echo end > "$T/$CASE/k") > "$T/$CASE/pick" 2>&1 & k=$!
    read -r -u "$kr" s
    echo > "$T/$CASE/go"
    [ "$s" != lock ] || read -r -u "$kr" _
    wait "$l" && wait "$k" && [ -z "$free" ] && [ "$s" = lock ] || { echo "free: $free; first from the pick: $s; pick: $(cat "$T/$CASE/pick")"; exit 1; }
    jq -e --argjson r "$r" ".[0] | .planRev == \$r and .saved.decision and (.decisions | map(.chosen)) == [\"B\", \"A\"]" "$T/$CASE/list" > /dev/null \
      && jq -e "has(\"chosen\") | not" "$PLANS/$p/artifacts/decision/D-01" > /dev/null'
  [ "$RC" = 0 ] || fail "plan list let the pick of D-01 none write between its reads, or gave a planRev, tick and decisions not all of the state before it (exit $RC): $(cat "$T/$CASE/run.out" "$T/$CASE/list")"
}
# Review E3 of issue 3221's follow-up. Bug it catches: a planner's talk line other than a mockup turn's had no mockup
# field, like every line saved before the field, so the Board could not tell an older mockup turn (read by its text)
# from a talk answer that ends with "[mockup v2 saved]", and drew the decisions of one of them wrongly.
t_planlinemockup() {
  setup '[]'
  # shellcheck disable=SC2016 # expanded where fx_in runs it
  fx_in '. "$HERE/lib/planrun.sh" && { planline 1 user "Decide."; planline 1 assistant $'"'"'Done.\n\n[mockup v2 saved]'"'"'
    planline 1 note "decision block 1 not saved: why"; planline 2 assistant "Here." "{\"mockup\": \"v2\"}"; } | jq -sc "map(if has(\"mockup\") then .mockup else \"none\" end)"'
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/run.out")" = '["none",null,"none","v2"]' ] \
    || fail "planline of a user line, a talk answer, a note and a mockup turn's line v2 did not give mockup none, null, none and v2 (exit $RC): $(cat "$T/$CASE/run.out")"
}
# Issue 3237 (B11, B6). Bug it catches: a run whose answer could not be saved (here the talk is read-only) left the plan
# running with no process; and a stop after an end of a run that failed before its end event priced the run again.
t_planfinishsave() {
  setup '[]'
  # shellcheck disable=SC2016 # expanded where fx_in runs it
  fx_in '. "$HERE/lib/planrun.sh" && . "$HERE/lib/planreview.sh" || exit 9
    f=$PLANS/p1
    mkdir -p "$f/runs" && : > "$f/messages.jsonl" && : > "$f/events.jsonl" || exit 9
    jq -cn "{id: \"p1\", planRev: 1, cli: \"claude\", model: \"claude-sonnet-5-5\", effort: \"high\", planusd: 5, state: \"running\", run: 1, pid: null, pstart: null}" > "$f/plan.json" \
      && jq -cn "{type: \"assistant\", message: {content: [{type: \"text\", text: \"an answer\"}]}}" > "$f/runs/1.out" && cp "$f/runs/1.out" "$f/runs/2.out" || exit 9
    chmod a-w "$f/messages.jsonl" && planfinish p1 1 done "" && jq -c "[.state, .reason]" "$f/plan.json" || exit 8
    plansave p1 ". + {state: \"running\", run: 2}" && chmod a-w "$f/events.jsonl" || exit 9
    ! planfinish p1 2 done "" 2> /dev/null && chmod u+w "$f/events.jsonl" && planstop p1 && jq -sc "map(select(.plan == \"p1\") | .run)" "$PLANS/spend.jsonl"'
  [ "$RC" = 0 ] && grep -qxF "[\"failed\",\"its answer could not be saved in the plan's folder\"]" "$T/$CASE/run.out" && [ "$(tail -n 1 "$T/$CASE/run.out")" = '[1,2]' ] \
    || fail "a run whose answer could not be saved stayed running, or a stop priced a run twice (exit $RC): $(cat "$T/$CASE/run.out")"
}

# Issue 3253. Bug it catches: a real planner wrote each option's pros and cons as lists of texts, with no visual, and
# the end of its turn (planfinish(), plandecsave()) refused every block, so the plan saved 0 decisions. Block 1 is that
# form: plan list gives it with pros and cons as one text each. Block 2 has a number in a pros list: it stays refused,
# with its note in the plan's events. Block 3, of PLANDECBYTES bytes and not JSON, is refused as not JSON: the lists'
# join once checked the size of jq's parse error, which holds the block, and named it over the bytes.
t_plandeclists() {
  local b='```decision' e='```'
  setup '[]'
  { printf '%s\n' "$b"; jq -cn '{id: "store", title: "Store", options: [{id: "A", name: "Files", pros: ["simple", "no server"], cons: ["no locks"]}, {id: "B", name: "SQLite", pros: ["WAL"], cons: []}]}'; printf '%s\n' "$e"
    printf '%s\n' "$b"; jq -cn '{id: "bad", title: "T", options: [{id: "A", name: "a", pros: ["fast", 3]}, {id: "B", name: "b"}]}'; printf '%s\n' "$e"
  } > "$T/$CASE/answer" || fail "the answer could not be written"
  # shellcheck disable=SC2016 # expanded where fx_in runs it
  fx_in '. "$HERE/lib/issueform.sh" && . "$HERE/lib/planrun.sh" && . "$HERE/lib/planreview.sh" || exit 1
    { printf "%s\n" "\`\`\`decision"; jq -nr --argjson m "$PLANDECBYTES" --arg p "{\"id\":\"big\",\"title\":\"" --arg s "\",}" \
        "\$p + (\"x\" * (\$m - (\$p | length) - (\$s | length))) + \$s"; printf "%s\n" "\`\`\`"; } >> "$T/$CASE/answer" || exit 1
    mkdir -p "$PLANS/p1/artifacts/decision" "$PLANS/p1/runs" && : > "$PLANS/p1/messages.jsonl" || exit 1
    jq -cn "{id: \"p1\", planRev: 1, cli: \"claude\", model: \"claude-sonnet-5-5\", effort: \"high\", planusd: 5, state: \"running\", run: 1, created: \"2026-01-01T00:00:00Z\"}" \
      > "$PLANS/p1/plan.json" || exit 1
    jq -cn --rawfile a "$T/$CASE/answer" "{type: \"assistant\", message: {content: [{type: \"text\", text: \$a}]}}" > "$PLANS/p1/runs/1.out" || exit 1
    planfinish p1 1 done "" || exit 2
    plancmd list | jq -c ".[0].decisions[] | [.id, [.options[] | [.pros, .cons]]]"
    jq -r "select(.kind == \"note\") | .text" "$PLANS/p1/events.jsonl"'
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/run.out")" = '["store",[["simple; no server","no locks"],["WAL",""]]]
decision block 2 not saved: use consecutive option ids from A through H, a name, text for summary, pros, cons, visual and visualHtml, and lists of text for worksWellWhen and watchOutFor
decision block 3 not saved: it is not JSON' ] \
    || fail "planfinish of the answer in $T/$CASE/answer did not save store with its lists of pros and cons as one text each, and refuse block 2 and block 3 with their notes (exit $RC): $(cat "$T/$CASE/run.out")"
}

# Catch a prompt that teaches the planner the wrong types, or a reader that accepts malformed visual options.
t_planaskform() {
  setup '[]'
  # shellcheck disable=SC2016 # expanded where fx_in runs it
  fx_in '. "$HERE/lib/planrun.sh" || exit 1
    jq -ne --argjson d "$PLANDECEXAMPLE" --arg a "$PLANASK" "$PLANDECJQ"'\''
      ($a | contains("plain English") and contains("without scripts or event-handler attributes (on*)")
        and contains("more options, keep A-D and add four extra options E-H") and contains("tasks in the plan in the order")) and (
      $d | decwhy == null and all(.options[]; has("visualHtml") and has("worksWellWhen") and has("watchOutFor"))
        and all(((.options[0].visualHtml = null), (.options[0].worksWellWhen = "local"),
                 (.options[0].watchOutFor = ["locks", 1]), (.options[1].id = "C")); decwhy != null))'\'''
  [ "$RC" = 0 ] || fail "decwhy or the visual fields in the planner example have the wrong form: $(cat "$T/$CASE/run.out")"
}

# Issue 3254. Bug it catches: the planner's instructions gave the form of a decision in words alone, and no check gave
# decwhy a block as the instructions show it. The example (PLANDECEXAMPLE) must pass decwhy, with 3 options and 2
# comparison rows and no chosen, and the prompt of a turn (planprompt()) must hold it in a decision fence.
t_plandecexample() {
  setup '[]'
  # shellcheck disable=SC2016 # expanded where fx_in runs it
  fx_in '. "$HERE/lib/planrun.sh" && . "$HERE/lib/planreview.sh" || exit 1
    jq -nc --argjson d "$PLANDECEXAMPLE" "$PLANDECJQ"'\''$d | [(decwhy // "ok"), (.options | length), (.comparison | length), has("chosen")]'\'' || exit 2
    mkdir -p "$PLANS/p1/artifacts/decision" && : > "$PLANS/p1/messages.jsonl" || exit 1
    jq -cn "{id: \"p1\", planRev: 1, cli: \"claude\", model: \"claude-sonnet-5-5\", effort: \"high\", planusd: 5, state: \"done\", run: 1, created: \"2026-01-01T00:00:00Z\"}" \
      > "$PLANS/p1/plan.json" || exit 1
    planprompt p1 "" "" "$CARDS/plans/p1.1" > "$T/$CASE/prompt" || exit 3
    grep -B1 -A1 -xF "$PLANDECEXAMPLE" "$T/$CASE/prompt" | sed -n "1p;3p"'
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/run.out")" = '["ok",3,2,false]
```decision
```' ] \
    || fail "PLANDECEXAMPLE was refused by decwhy or is not 3 options and 2 rows with no chosen, or the prompt in $T/$CASE/prompt does not hold it in a decision fence (exit $RC): $(cat "$T/$CASE/run.out")"
}

# Issue 3254. Bug it catches: a real planner wrote each comparison row as an object {label, cells}, and the end of its
# turn (planfinish(), plandecsave()) refused every block. Block 1 has one such row and one row as a list: plan list
# gives both as one list of texts. Block 2 has a number in its cells: it stays refused, with its note in the events.
t_plandecrows() {
  local b='```decision' e='```'
  setup '[]'
  { printf '%s\n' "$b"; jq -cn '{id: "store", title: "Store", options: [{id: "A", name: "Files"}, {id: "B", name: "SQLite"}], comparison: [{label: "Locks", cells: ["no", "yes"]}, ["Server", "none", "none"]]}'; printf '%s\n' "$e"
    printf '%s\n' "$b"; jq -cn '{id: "bad", title: "T", options: [{id: "A", name: "a"}, {id: "B", name: "b"}], comparison: [{label: "Size", cells: ["1", 2]}]}'; printf '%s\n' "$e"
  } > "$T/$CASE/answer" || fail "the answer could not be written"
  # shellcheck disable=SC2016 # expanded where fx_in runs it
  fx_in '. "$HERE/lib/issueform.sh" && . "$HERE/lib/planrun.sh" && . "$HERE/lib/planreview.sh" || exit 1
    mkdir -p "$PLANS/p1/artifacts/decision" "$PLANS/p1/runs" && : > "$PLANS/p1/messages.jsonl" || exit 1
    jq -cn "{id: \"p1\", planRev: 1, cli: \"claude\", model: \"claude-sonnet-5-5\", effort: \"high\", planusd: 5, state: \"running\", run: 1, created: \"2026-01-01T00:00:00Z\"}" \
      > "$PLANS/p1/plan.json" || exit 1
    jq -cn --rawfile a "$T/$CASE/answer" "{type: \"assistant\", message: {content: [{type: \"text\", text: \$a}]}}" > "$PLANS/p1/runs/1.out" || exit 1
    planfinish p1 1 done "" || exit 2
    plancmd list | jq -c ".[0].decisions[] | [.id, .comparison]"
    jq -r "select(.kind == \"note\") | .text" "$PLANS/p1/events.jsonl"'
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/run.out")" = '["store",[["Locks","no","yes"],["Server","none","none"]]]
decision block 2 not saved: its comparison is not rows of a label and one cell for each option' ] \
    || fail "planfinish of the answer in $T/$CASE/answer did not save store with its row objects as lists of texts, and refuse block 2 with its note (exit $RC): $(cat "$T/$CASE/run.out")"
}
