#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 240
# Engine cases: non-runner planner metadata, budget, purge and title cases (`conveyor.sh plan rename|budget|archive|purge|list|move`).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/planfile.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/plan.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/revivecase.sh"
# A waiting list mixed old seat prices with new totals and reread spend for running reviews.
t_planlistledger() {
  local p other=abcdef012345
  pl_bare
  p=$ST/plans
  mkdir "$p/$other" && jq --arg id "$other" '.id=$id' "$p/$PFID/plan.json" > "$p/$other/plan.json" || fail "second plan"
  printf '{"plan":"%s","run":1,"usd":null}\n{"plan":"%s","run":2,"usd":0}\n' "$other" "$other" > "$p/spend.jsonl"
  mkdir -p "$p/$PFID/reviews/2"
  jq -cn --argjson pid "$$" --arg ps "$(p_started "$$")" \
    '{round:2,state:"running",pid:$pid,pstart:$ps,seats:[{seat:1,role:"reviewer"}]}' > "$p/$PFID/reviews/2/round.json"
  printf '{"plan":"%s","review":1,"seat":1,"usd":2}\n' "$PFID" >> "$p/spend.jsonl"
  printf '{"plan":"%s","run":1,"usd":2}\n{"plan":"%s","review":2,"seat":1,"usd":4}\n' "$PFID" "$PFID" > "$T/$CASE/write"
  # Wait for the real list to contend before finishing the write. A helper alone cannot show when the list reads.
  # shellcheck disable=SC2016 # expanded in fx_in
  fx_in 'd=$T/$CASE
    mkfifo "$d/event" && exec {event}<> "$d/event" && exec {writer}>>"$ST/plans/index.lock" && flock "$writer" || exit 1
    (
      exec {writer}>&-
      flock() {
        if [[ $1 == -s ]] && ! command flock -n "$@"; then echo waiting >&"$event"; fi
        command flock "$@"
      }
      jq() { [[ ${*: -1} != "$ST/plans/spend.jsonl" ]] || echo read >> "$T/$CASE/reads"; command jq "$@"; }
      set -- plan list --all
      . "$HERE/commands/plan.sh"
    ) > "$d/list" & reader=$!
    read -r -t 10 -u "$event" signal && cat "$d/write" >> "$ST/plans/spend.jsonl"
    flock -u "$writer"
    wait "$reader" && [[ $signal == waiting && $(cat "$d/reads") == read ]]'
  [ "$RC" = 0 ] && jq -e --arg id "$PFID" 'length == 2 and all(.seatUsd | map(.usd) == [3]) and
    all(if .id == $id then .spent == 8 and .runUsd == 2 and .live.usd == 4
        else .spent == null and .runUsd == 0 end)' "$T/$CASE/list" >/dev/null ||
    fail "plan list reread spend or mixed snapshots: $(cat "$T/$CASE/run.out" "$T/$CASE/list")"
}
# A reviewed draft used to parse and hash decisions again for its ticks and freshness.
t_planlistartifacts() {
  local a
  pf_setup
  a=$ST/plans/$PFID/artifacts/decision
  jq -cn '{id:"D1",title:"Store",chosen:"A",options:[{id:"A",name:"Files",visualHtml:("x"*150000)},{id:"B",name:"SQLite"}]}' > "$a/D1"
  pf_recorddraft
  pf_round '[]'
  # shellcheck disable=SC2016 # expanded in fx_in
  fx_in 'eval "$(declare -f p_sha256 | sed "1s/p_sha256/original_sha/")"
    p_sha256() {
      for file in "$ST"/plans/*/artifacts/*/*; do
        if [[ /dev/stdin -ef $file ]]; then echo "${file##*/}" >> "$T/$CASE/hashes"; fi
      done
      original_sha
    }
    jq() {
      local arg
      for arg in "$@"; do
        [[ $arg != */decision/D1 ]] || echo parse >> "$T/$CASE/parses"
      done
      command jq "$@"
    }
    set -- plan list
    . "$HERE/commands/plan.sh"'
  [ "$RC" = 0 ] && [ "$(cat "$T/$CASE/parses")" = parse ] && [ "$(sort "$T/$CASE/hashes" | uniq -d)" = "" ] &&
    grep -qx D1 "$T/$CASE/hashes" && jq -e --arg sha "$(p_sha256 < "$a/D1")" '.[0] |
      .saved.decision and .saved.review and .batchFresh and .decisionShas == [$sha] and
      (.decisions[0].options[0].visualHtml | length) == 150000' "$T/$CASE/run.out" >/dev/null ||
    fail "large decision lost, reread or rehashed: $(head -c 500 "$T/$CASE/run.out")"
}
# A list must finish an interrupted edit before it hashes the plan or returns the batch.
t_planlistpending() {
  local d edit
  pf_setup
  d=$ST/plans/$PFID
  edit=$(jq -c --slurpfile b "$d/artifacts/decision/batch" '{id,target:(.planRev+1),markdown:"# Updated",draftPoints:[],
    batch:($b[0] | .issues[0].title="Updated")}' "$d/plan.json") || fail "edit input"
  printf '%s\n%s\n' "$(p_sha256 <<<"$edit")" "$edit" > "$d/.edit.pending"
  loop plan list --all | jq -e --argjson rev "$(jq .target <<<"$edit")" '.[0] |
    .planRev == $rev and .batch[0].title == "Updated" and .round.stale and (.saved.review | not)' >/dev/null &&
    [ ! -e "$d/.edit.pending" ] || fail "list exposed a partial edit"
}
# A description-only edit was lost, or a later name-only save cleared it. Archive must keep the plan listed.
t_planmetadata() {
  local f
  pl_bare
  f=$ST/plans/$PFID/plan.json
  printf 'First' | loop plan rename "$PFID" --rev "$(jq .planRev "$f")" - --description brief || fail "rename failed"
  jq -e '.name == "First" and .description == "brief"' "$f" >/dev/null || fail "rename lost a field"
  printf 'First' | loop plan rename "$PFID" --rev "$(jq .planRev "$f")" - --description revised || fail "description edit failed"
  printf 'Next' | loop plan rename "$PFID" --rev "$(jq .planRev "$f")" - || fail "name edit failed"
  loop plan archive "$PFID" --rev "$(jq .planRev "$f")" || fail "archive failed"
  loop plan list | jq -e '.[0] | .name == "Next" and .description == "revised" and (.archivedAt | fromdate > 0) and .shots == []' >/dev/null \
    || fail "archive lost the plan, description or date"
  loop plan unarchive "$PFID" --rev "$(jq .planRev "$f")" || fail "unarchive failed"
  loop plan list | jq -e '.[0] | has("archivedAt") and .archivedAt == null' >/dev/null || fail "archive date remained"
}
# Purge must protect both old plans without deletedAt and restored plans with deletedAt null.
t_planpurge() {
  local d rev
  pl_bare
  d=$ST/plans/$PFID
  for rev in delete restore delete; do
    if [ "$rev" = delete ]; then
      loop plan purge "$PFID" --rev "$(jq .planRev "$d/plan.json")" && fail "purged an active plan"
    fi
    loop plan "$rev" "$PFID" --rev "$(jq .planRev "$d/plan.json")" || fail "$rev failed"
  done
  rev=$(jq .planRev "$d/plan.json")
  loop plan purge "$PFID" --rev "$((rev - 1))" && fail "stale purge accepted"
  loop plan purge "$PFID" --rev "$rev" && [ ! -e "$d" ] || fail "purge left plan files"
}
# Issue 3604. Bug it catches: plantitle() hard-cut briefs mid-word without `…` and ignored drafted `# ` H1 headings.
t_plantitle() {
  local c p=$T/$CASE/p b='Add a copy button to the plan header so users can copy the generated link'
  pl_bare
  for c in "$b easily|$b easily" "$b easily now|$b…" "$b right now|$b right…" "$(printf 'X%.0s' {1..85})|$(printf 'X%.0s' {1..79})…"; do
    printf '{"role":"user","text":"%s"}\n' "${c%|*}" > "$ST/plans/$PFID/messages.jsonl"
    [ "$(loop plan list | jq -r '.[0].title')" = "${c#*|}" ] || fail "wrong brief title for ${c%|*}"
  done
  printf '## Not H1\n# Later\n' > "$p" && pf_put decision plan "$p"
  [ "$(loop plan list | jq -r '.[0].title')" = "$(printf 'X%.0s' {1..79})…" ] || fail "non-H1 plan overrode brief"
  printf '\n# Trim automatic plan titles on word boundaries and adopt the drafted heading cleanly now\n' > "$p" && pf_put decision plan "$p"
  [ "$(loop plan list | jq -r '.[0].title')" = 'Trim automatic plan titles on word boundaries and adopt the drafted heading…' ] || fail "long H1 not trimmed"
  printf 'Custom name' | loop plan rename "$PFID" --rev "$(pl_rec "$PFID" .planRev)" - || fail "rename failed"
  printf '# Drafted heading\n' > "$p" && pf_put decision plan "$p"
  loop plan list | jq -e '.[0] | .name == "Custom name" and .title == "Drafted heading"' >/dev/null || fail "manual name lost"
}
# A move left screenshots pointing into the deleted source, even when the copy lacked an image.
t_planmoveshots() {
  local src tgt tplans rev png jpg image=$T/$CASE/image dst
  pl_move_setup
  dst=$tplans/$PFID
  printf '\211PNG\r\n\032\n' > "$image"
  png=$(loop plan shots add "$PFID" screen "$image") || fail "PNG upload failed"
  # An older move left this image in attachments but its path in the previous project.
  jq --arg old "$T/$CASE/old/plans/$PFID/attachments/$png.png" '.shots[0].path = $old' \
    "$src/plan.json" > "$src/plan.json.tmp" && mv "$src/plan.json.tmp" "$src/plan.json" || fail "legacy path setup failed"
  printf '\377\330\377\340' > "$image"
  jpg=$(loop plan shots add "$PFID" photo "$image") || fail "JPEG upload failed"
  rev=$(pl_rec "$PFID" .planRev)
  rm "$src/attachments/$jpg.jpg" || fail "could not remove second image"
  loop plan move "$PFID" --to beta --rev "$rev" 2>"$T/$CASE/error" && fail "moved without second image"
  grep -q screenshot "$T/$CASE/error" && [ ! -e "$dst" ] && [ -f "$src/attachments/$png.png" ] \
    || fail "missing screenshot did not leave the plan in place"
  cp "$image" "$src/attachments/$jpg.jpg" || fail "could not restore second image"
  loop plan move "$PFID" --to beta --rev "$rev" && [ ! -e "$src" ] || fail "move left source behind"
  CONVEYOR_MAIN=$tgt CONVEYOR_CARDS=$T/$CASE/cards bash "$SRC/conveyor.sh" plan shots list "$PFID" \
    | jq -e --arg a "$dst/attachments/$png.png" --arg b "$dst/attachments/$jpg.jpg" \
      'map(.path) == [$a, $b]' >/dev/null || fail "moved screenshots still point to source"
  fx_in ". \"\$HERE/lib/planshots.sh\" && planshotcopy '$dst/plan.json' '$R'"
  [ "$RC" = 0 ] && [ -s "$R.rv/shots/$png.png" ] && cmp "$image" "$R.rv/shots/$jpg.jpg" \
    || fail "planner lost moved screenshots"
  chmod -R u+w "$R.rv" || fail "could not unlock planner copies for cleanup"
}
# Bug it catches (#3891 D3): plan move left the plan behind in the source, dropped messages or spend lines,
# allowed moving a plan with a filed issue, running review, unfinished filing or run in progress, or skipped locking both records' index.lock.
t_planmove() {
  local src tgt tplans rev slk tlk mp msg='{"run":1,"role":"user","text":"move me","time":"2026-12-01T00:00:00Z"}'
  pl_move_setup
  printf '%s\n' "$msg" > "$src/messages.jsonl" || fail "messages write failed"
  printf '{"plan":"%s","run":1,"usd":2.94}\n{"plan":"%s","review":1,"seat":1,"usd":0.50}\n{"plan":"otherplan123","run":1,"usd":1.25}\n' \
    "$PFID" "$PFID" > "$ST/plans/spend.jsonl" || fail "source spend write failed"
  printf '{"plan":"existing1234","run":1,"usd":3.00}\n' > "$tplans/spend.jsonl" || fail "target spend write failed"
  rev=$(pl_rec "$PFID" .planRev)
  # Refuses stale rev and unknown project without moving.
  loop plan move "$PFID" --to beta --rev "$((rev + 1))" 2>/dev/null && fail "stale rev accepted"
  loop plan move "$PFID" --to missing --rev "$rev" 2>/dev/null && fail "unknown target accepted"
  # Refuses a plan with a run in progress, running review, unfinished filing, or filed issue (via planidle).
  jq '.state = "running"' "$src/plan.json" > "$src/plan.json.tmp" && mv "$src/plan.json.tmp" "$src/plan.json"
  loop plan move "$PFID" --to beta --rev "$rev" 2>/dev/null && fail "moved running plan"
  jq '.state = "done"' "$src/plan.json" > "$src/plan.json.tmp" && mv "$src/plan.json.tmp" "$src/plan.json"
  mkdir -p "$src/reviews/1"
  printf '{"round":1,"state":"running","pid":null,"pstart":null}\n' > "$src/reviews/1/round.json"
  loop plan move "$PFID" --to beta --rev "$rev" 2>/dev/null && fail "moved plan with running review"
  rm -rf "$src/reviews"
  mkdir -p "$src/filing"
  printf '{"state":"stopped","issues":[{"at":1,"state":"pending"}]}\n' > "$src/filing/journal.json"
  loop plan move "$PFID" --to beta --rev "$rev" 2>/dev/null && fail "moved plan with unfinished filing"
  printf '{"state":"done","issues":[{"at":1,"state":"filed","number":7}]}\n' > "$src/filing/journal.json"
  loop plan move "$PFID" --to beta --rev "$rev" 2>/dev/null && fail "moved filed plan"
  rm -rf "$src/filing"
  # Source index.lock contention: hold source lock, wait for move's flock, bump planRev, release -> refused.
  exec {slk}>>"$ST/plans/index.lock" && flock "$slk" || fail "source lock failed"
  # No Zygote (ZYG_LOOP empty): rv_lockwaits checks $mp and its descendants, not a Zygote fork.
  ( exec {slk}>&-; ZYG_LOOP='' loop plan move "$PFID" --to beta --rev "$rev" ) 2>"$T/$CASE/src.err" & mp=$!
  # Poll: flock waiting on the held source index.lock emits no FIFO event before acquiring it.
  wait_until "rv_lockwaits $mp || ! kill -0 $mp 2>/dev/null" || { flock -u "$slk"; exec {slk}>&-; wait "$mp" 2>/dev/null; fail "move did not wait on source lock"; }
  rv_lockwaits "$mp" && [ ! -e "$tplans/$PFID" ] || { flock -u "$slk"; exec {slk}>&-; wait "$mp" 2>/dev/null; fail "move bypassed source index.lock"; }
  jq '.planRev += 1' "$src/plan.json" > "$src/plan.json.tmp" && mv "$src/plan.json.tmp" "$src/plan.json"
  flock -u "$slk"; exec {slk}>&-
  if wait "$mp"; then fail "move accepted rev changed while source index.lock was held"; fi
  [ -e "$src" ] && [ ! -e "$tplans/$PFID" ] || fail "move changed files after source lock conflict"
  rev=$(pl_rec "$PFID" .planRev)
  # Target index.lock contention: hold target lock, wait for move's flock, place conflicting target plan, release -> refused.
  exec {tlk}>>"$tplans/index.lock" && flock "$tlk" || fail "target lock failed"
  # No Zygote (ZYG_LOOP empty): rv_lockwaits checks $mp and its descendants, not a Zygote fork.
  ( exec {tlk}>&-; ZYG_LOOP='' loop plan move "$PFID" --to beta --rev "$rev" ) 2>"$T/$CASE/tgt.err" & mp=$!
  # Poll: flock waiting on the held target index.lock emits no FIFO event before acquiring it.
  wait_until "rv_lockwaits $mp || ! kill -0 $mp 2>/dev/null" || { flock -u "$tlk"; exec {tlk}>&-; wait "$mp" 2>/dev/null; fail "move did not wait on target lock"; }
  rv_lockwaits "$mp" && [ ! -e "$tplans/$PFID" ] || { flock -u "$tlk"; exec {tlk}>&-; wait "$mp" 2>/dev/null; fail "move bypassed target index.lock"; }
  mkdir -p "$tplans/$PFID" && printf '{"id":"%s","conflict":true}\n' "$PFID" > "$tplans/$PFID/plan.json"
  flock -u "$tlk"; exec {tlk}>&-
  if wait "$mp"; then fail "move overwrote target plan created while target index.lock was held"; fi
  [ -e "$src" ] && jq -e '.conflict == true' "$tplans/$PFID/plan.json" >/dev/null || fail "move corrupted source or conflicting target"
  rm -rf "${tplans:?}/${PFID:?}"
  # Moves cleanly when idle and unfiled, preserving id, planRev, messages, and spend lines, and removes source.
  loop plan move "$PFID" --to beta --rev "$rev" >/dev/null || fail "move failed"
  [ ! -e "$src" ] || fail "source folder remained after move"
  [ -f "$tplans/$PFID/plan.json" ] || fail "target plan.json missing"
  [ "$(jq -r '.id' "$tplans/$PFID/plan.json")" = "$PFID" ] || fail "target plan id changed"
  [ "$(jq -r '.planRev' "$tplans/$PFID/plan.json")" = "$rev" ] || fail "target planRev changed"
  [ "$(cat "$tplans/$PFID/messages.jsonl")" = "$msg" ] || fail "target messages changed"
  [ "$(jq -sc --arg p "$PFID" 'map(select(.plan == $p)) | length' "$ST/plans/spend.jsonl")" = 0 ] || fail "moved plan spend stayed in source"
  [ "$(jq -sc 'map([.plan, .usd])' "$ST/plans/spend.jsonl")" = '[["otherplan123",1.25]]' ] || fail "source spend for other plan changed"
  CONVEYOR_MAIN=$tgt CONVEYOR_CARDS=$T/$CASE/cards bash "$SRC/conveyor.sh" plan list \
    | jq -e --arg p "$PFID" '.[0] | .id == $p and ((.spent - 3.44) | fabs < 0.0001)' >/dev/null \
    || fail "target plan list did not preserve moved spend"
  jq -se 'map(select(.plan == "existing1234") | .usd) == [3]' "$tplans/spend.jsonl" >/dev/null || fail "target existing spend changed"
}
# Issue 3903. Bug it catches: plan budget accepted non-positive, malformed or leading-zero amounts, stale/bad --rev,
# or busy plans (running turn, review or filing), or failed to update planusd and increment planRev.
t_planbudgetset() {
  local d f rev bad out rc
  pl_bare
  d=$ST/plans/$PFID
  f=$d/plan.json
  rev=$(jq .planRev "$f")
  loop plan budget "$PFID" 12.5 --rev "$rev" >/dev/null || fail "valid plan budget with --rev failed"
  [ "$(pl_rec "$PFID" '[.planusd, .planRev] | @tsv')" = $'12.5\t'"$((rev + 1))" ] \
    || fail "planusd or planRev wrong after --rev update: $(pl_rec "$PFID" .)"
  rev=$((rev + 1))
  loop plan budget "$PFID" 20 >/dev/null || fail "valid plan budget without --rev failed"
  [ "$(pl_rec "$PFID" '[.planusd, .planRev] | @tsv')" = $'20\t'"$((rev + 1))" ] \
    || fail "planusd or planRev wrong after update without --rev: $(pl_rec "$PFID" .)"
  rev=$((rev + 1))
  cp "$f" "$T/$CASE/before"
  for bad in "0 --rev $rev" "0.00 --rev $rev" "-5 --rev $rev" "abc --rev $rev" "1000000 --rev $rev" \
    "1.2345678 --rev $rev" "05 --rev $rev" "00.5 --rev $rev" "10 --rev $((rev - 1))" "10 --rev x" "10 --bad $rev"; do
    # shellcheck disable=SC2086 # words are separate CLI args
    out=$(loop plan budget "$PFID" $bad 2>&1); rc=$?
    [ "$rc" = 2 ] && cmp -s "$f" "$T/$CASE/before" || fail "plan budget $bad not refused cleanly (rc=$rc): $out"
  done
  jq -c '.state = "running"' "$T/$CASE/before" > "$f"
  out=$(loop plan budget "$PFID" 30 --rev "$rev" 2>&1); rc=$?
  [ "$rc" = 2 ] && [ "$(pl_rec "$PFID" '[.planusd, .planRev] | @tsv')" = $'20\t'"$rev" ] \
    || fail "running plan accepted (rc=$rc): $out"
  cp "$T/$CASE/before" "$f"
  mkdir -p "$d/reviews/1"
  printf '{"round":1,"state":"running"}\n' > "$d/reviews/1/round.json"
  out=$(loop plan budget "$PFID" 30 --rev "$rev" 2>&1); rc=$?
  [ "$rc" = 2 ] && cmp -s "$f" "$T/$CASE/before" || fail "running review accepted (rc=$rc): $out"
  rm -rf "$d/reviews"
  mkdir -p "$d/filing"
  printf '{"state":"stopped","issues":[]}\n' > "$d/filing/journal.json"
  out=$(loop plan budget "$PFID" 30 --rev "$rev" 2>&1); rc=$?
  [ "$rc" = 2 ] && cmp -s "$f" "$T/$CASE/before" || fail "unfinished filing accepted (rc=$rc): $out"
  rm -rf "$d/filing"
  out=$(loop plan budget "$PFID" 0.000001 --rev "$rev" 2>&1) || fail "smallest valid dollar amount refused: $out"
  [ "$(pl_rec "$PFID" '[.planusd, .planRev] | @tsv')" = $'0.000001\t'"$((rev + 1))" ] \
    || fail "smallest valid dollar amount wrong: $(pl_rec "$PFID" .)"
}

# Bug it catches (#4981 E5): planspend() dropped Antigravity conversation_id, so outside-cost exclusions could not skip it.
# Live planuse() reads must omit agyId; only planspend() requests it.
t_planagyid() {
  setup '[]'
  mkdir -p "$ST/plans" || fail "plans directory"
  cat > "$T/$CASE/agy.out" <<'EOF'
{"event":"init","init":{"model":"gemini-4-neon-high","conversation_id":"conv-plan-1"}}
{"event":"result","result":{"conversation_id":"conv-plan-1","status":"SUCCESS","num_turns":1,"usage":{"input_tokens":100,"cache_read_tokens":0,"output_tokens":20}}}
EOF
  fx_in '. "$HERE/lib/planrun.sh" || exit 1
    stepsusd() { echo 0.25; }
    planuse antigravity gemini-4-neon-high "" "'"$T/$CASE/agy.out"'" > "'"$T/$CASE/live.json"'" || exit 1
    planspend "{\"plan\":\"0123456789ab\",\"run\":1,\"cli\":\"antigravity\"}" antigravity gemini-4-neon-high "" "'"$T/$CASE/agy.out"'"'
  [ "$RC" = 0 ] || fail "planuse/planspend failed (rc=$RC): $(cat "$T/$CASE/run.out")"
  jq -e 'has("agyId") | not' "$T/$CASE/live.json" > /dev/null \
    || fail "planuse() included agyId without being asked by planspend(): $(cat "$T/$CASE/live.json")"
  jq -e '.step.agyId == "conv-plan-1"' "$ST/plans/spend.jsonl" > /dev/null \
    || fail "planspend did not keep Antigravity conversation_id as step.agyId: $(cat "$ST/plans/spend.jsonl")"
}
