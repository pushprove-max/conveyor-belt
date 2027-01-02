#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: the loop labels open issues that have no area label from labels.areaPaths (labelissues(),
# lib/areas.sh; asked(), lib/issues.sh; healsareas(), lib/areas.sh).
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# Wrap gh on PATH without modifying spine helper tests/stubs/gh. Tracks repo labels in $STUB/repo-labels, records
# label list/create/add-label calls in $STUB/label-calls, updates $STUB/issues.json on --add-label, returns real gh's
# missing-label error when a label is absent, and honors $STUB/label-fail-create, $STUB/label-fail-edit,
# $STUB/label-fail-edit-msg, $STUB/label-edit-cmd and $STUB/viewer-permission.
areaghwrap() {
  local bin=$T/$CASE/areagh real
  real=$(command -v gh) || fail "no gh stub on PATH"
  mkdir -p "$bin"
  # stub: simulates label list/create, issue edit --add-label and GraphQL viewerPermission while forwarding the rest
  cat > "$bin/gh" <<EOF
#!/usr/bin/env bash
set -u
REAL=$(printf %q "$real")
STUB=$(printf %q "$STUB")
case "\${1:-} \${2:-}" in
  "label list")
    printf 'list\n' >> "\$STUB/label-calls"
    [ -f "\$STUB/repo-labels" ] && cat "\$STUB/repo-labels"
    exit 0 ;;
  "label create")
    l=''
    shift 2
    while [ \$# -gt 0 ]; do
      if [ "\$1" = -- ]; then shift; l=\${1:-}; break; fi
      l=\$1; shift
    done
    printf 'create %s\n' "\$l" >> "\$STUB/label-calls"
    if [ -f "\$STUB/label-fail-create" ] && grep -qxF -- "\$l" "\$STUB/label-fail-create"; then
      if [ -f "\$STUB/label-fail-create-msg" ]; then
        cat "\$STUB/label-fail-create-msg" >&2
      else
        printf 'HTTP 403: cannot create label %s\n' "\$l" >&2
      fi
      exit 1
    fi
    printf '%s\n' "\$l" >> "\$STUB/repo-labels"
    exit 0 ;;
  "issue edit")
    n=\${3:-}; add=''
    shift 3
    while [ \$# -gt 0 ]; do
      if [ "\$1" = --add-label ] && [ \$# -gt 1 ]; then add=\$2; shift 2
      else shift; fi
    done
    if [ -n "\$add" ]; then
      printf 'edit %s %s\n' "\$n" "\$add" >> "\$STUB/label-calls"
      [ ! -f "\$STUB/label-edit-cmd" ] || . "\$STUB/label-edit-cmd"
      if [ -f "\$STUB/label-fail-edit" ] && grep -qxF -- "\$n" "\$STUB/label-fail-edit"; then
        if [ -f "\$STUB/label-fail-edit-msg" ]; then
          cat "\$STUB/label-fail-edit-msg" >&2
        else
          printf 'HTTP 502: Bad Gateway\nline two\n' >&2
        fi
        exit 1
      fi
      if [ ! -f "\$STUB/repo-labels" ] || ! grep -qxF -- "\$add" "\$STUB/repo-labels"; then
        printf "could not add label: '%s' not found\n" "\$add" >&2
        exit 1
      fi
      jq -c --argjson n "\$n" --arg l "\$add" 'map(if .number == \$n then .labels = ((.labels // []) | if any(.[]; .name == \$l) then . else . + [{name: \$l}] end) else . end)' "\$STUB/issues.json" > "\$STUB/issues.json.new" \
        && mv -f "\$STUB/issues.json.new" "\$STUB/issues.json"
      exit 0
    fi ;;
  "api graphql")
    if [ -f "\$STUB/viewer-permission" ] && [[ \$* == *authorAssociation* ]]; then
      vp=\$(cat "\$STUB/viewer-permission")
      "\$REAL" "\$@" | jq -c --arg vp "\$vp" '.data.repository.viewerPermission = \$vp'
      exit "\${PIPESTATUS[0]}"
    fi ;;
esac
exec "\$REAL" "\$@"
EOF
  chmod +x "$bin/gh"
  export PATH="$bin:$PATH"
}

# Set this repository's exact labels.areaPaths map on the test pack.
areasetmap() {
  local map
  map=$(jq -c '.labels.areaPaths' "$SRC/../.conveyor/project.json") || fail "read repo areaPaths"
  tune ".labels.areaPaths = $map"
}

areaput() { # <number> <body> <label>...
  local n=$1 b=$2; shift 2
  jq -cn --argjson n "$n" --arg b "$b" '{number:$n,title:"issue \($n)",body:$b,milestone:null,createdAt:"2027-01-01T00:00:00Z",labels:($ARGS.positional|map({name:.})),authorAssociation:"OWNER"}' --args "$@"
}

# Bug it catches: outside issues opened with no area label stayed unlabeled on the Board and bypassed area rules;
# held issues, existing area labels (including ones outside the map), missing repo labels, and zero extra label list
# reads on the loop path must all work properly.
t_areaissuesread() {
  local iss
  iss=$(jq -cs '.' < <(
    areaput 10 "Check conveyor/foreman/main.py for the retry bug."
    areaput 11 "A note with no file path at all."
    areaput 12 "Names conveyor/foreman/main.py but already labeled." "area:custom" "bug"
    areaput 13 "Held issue touching conveyor/foreman/main.py." "P1"
  ))
  setup "$iss"
  areasetmap
  areaghwrap
  printf 'area:plugin\nbug\nP1\n' > "$STUB/repo-labels"
  printf '{"held":[13],"startSeen":[],"released":{},"order":[]}\n' > "$ST/control.json"
  fx_in 'asked > /dev/null && { [ -z "${areapid:-}" ] || wait "$areapid"; }'
  [ "$RC" = 0 ] || fail "asked failed (rc=$RC): $(cat "$T/$CASE/run.out")"
  # #10 gets area:engine/foreman (creating missing label first); #11 gets other (area:plugin);
  # #12 keeps exactly area:custom and bug; #13 gets area:engine/foreman, keeps P1, and stays held.
  jq -e '
    (INDEX(.[]; .number)) as $by
    | ($by["10"].labels | map(.name)) == ["area:engine/foreman"]
    and ($by["11"].labels | map(.name)) == ["area:plugin"]
    and ($by["12"].labels | map(.name)) == ["area:custom", "bug"]
    and ($by["13"].labels | map(.name) | sort) == ["P1", "area:engine/foreman"]' "$STUB/issues.json" >/dev/null \
    || fail "GitHub issues did not get expected labels: $(cat "$STUB/issues.json")"
  jq -e '
    (INDEX(.[]; .number)) as $by
    | ($by["10"].labels | map(.name)) == ["area:engine/foreman"]
    and ($by["11"].labels | map(.name)) == ["area:plugin"]
    and ($by["12"].labels | map(.name)) == ["area:custom", "bug"]
    and ($by["13"].labels | map(.name) | sort) == ["P1", "area:engine/foreman"]' "$ST/issues.json" >/dev/null \
    || fail "saved issues.json did not reflect newly added labels: $(cat "$ST/issues.json")"
  jq -e '.held == [13]' "$ST/control.json" >/dev/null || fail "held issue #13 did not stay held: $(cat "$ST/control.json")"
  ! grep -q '^list$' "$STUB/label-calls" \
    || fail "loop path sent an extra label list read: $(cat "$STUB/label-calls")"
  [ "$(grep -c '^create area:engine/foreman$' "$STUB/label-calls")" = 1 ] \
    || fail "missing label area:engine/foreman was not created once: $(cat "$STUB/label-calls")"
  ! grep -q '^create area:plugin$' "$STUB/label-calls" \
    || fail "existing label area:plugin should not be created: $(cat "$STUB/label-calls")"
  # Second read when every open issue already has an area makes zero label calls.
  : > "$STUB/label-calls"
  fx_in 'asked > /dev/null && { [ -z "${areapid:-}" ] || wait "$areapid"; }'
  [ "$RC" = 0 ] || fail "second asked failed (rc=$RC): $(cat "$T/$CASE/run.out")"
  [ ! -s "$STUB/label-calls" ] || fail "second read sent label calls when none needed: $(cat "$STUB/label-calls")"
}

# Bug it catches: label writes must not delay saving issues.json or picking the next card on startup (E1); a refused
# write must log one line naming each affected issue (E5) and back off for 1 hour without blocking the loop.
t_areaissuesrefused() {
  local iss err pickout
  iss=$(jq -cs '.' < <(
    areaput 20 "Touches conveyor/foreman/main.py"
    areaput 21 "Touches docs/commands.md"
    areaput 22 "No path here."
    areaput 23 "Touches docs/configuration.md"
  ))
  setup "$iss"
  areasetmap
  areaghwrap
  printf 'area:engine/foreman\narea:plugin\n' > "$STUB/repo-labels"
  printf '20\n' > "$STUB/label-fail-edit"
  printf 'area:docs\n' > "$STUB/label-fail-create"
  # Block #20's label edit on an event barrier and prove asked() saves issues.json and pick() succeeds before edit finishes.
  local es er
  ev_open editstarted && es=$evp
  ev_open editrelease && er=$evp
  cat > "$STUB/label-edit-cmd" <<EOF
if [ "\$n" = 20 ] && [ ! -e "\$STUB/edit-once" ]; then
  : > "\$STUB/edit-once"
  printf '1\n' > $(printf %q "$es")
  read -r _ < $(printf %q "$er")
fi
EOF
  # Real background label worker runs asynchronously after issuesave() publishes $ISSUES.
  rm -f "$ST/issues.json" "$ST/issues.seen"
  fx_in '
    CONVEYOR_NOW=10000 asked > /dev/null || exit 1
    [ -s "$ISSUES" ] || { echo "issues.json not saved before label write" >&2; exit 2; }
    issuesaved || { echo "issuesaved failed while label write blocked" >&2; exit 3; }
    p=$(locked pick "" "" "$issues") || exit 4
    echo "PICKED:$p"
    ev_wait editstarted 20 || { echo "label edit never started" >&2; exit 5; }
    ev_signal editrelease
    [ -z "${areapid:-}" ] || wait "$areapid"
  '
  [ "$RC" = 0 ] || fail "asked/pick blocked on label write (rc=$RC): $(cat "$T/$CASE/run.out")"
  err=$(<"$T/$CASE/run.out")
  pickout=$(sed -n 's/^PICKED://p' <<<"$err")
  pickout=${pickout%%$'\n'*}
  [ -n "$pickout" ] && [ "$pickout" != wait ] && [ "$pickout" != empty ] \
    || fail "pick did not proceed while label write was blocked: $err"
  [[ $err == *"#20 could not be given the label area:engine/foreman"*"HTTP 502: Bad Gateway line two"* ]] \
    || fail "missing single-line refusal log for #20: $err"
  [[ $err == *"#21 could not be given the label area:docs"*"HTTP 403: cannot create label area:docs"* ]] \
    || fail "missing single-line refusal log naming #21 for refused label create: $err"
  [[ $err == *"#23 could not be given the label area:docs"*"HTTP 403: cannot create label area:docs"* ]] \
    || fail "missing single-line refusal log naming #23 for skipped label create: $err"
  # #22 still got area:plugin.
  jq -e 'any(.[]; .number == 22 and (.labels | map(.name)) == ["area:plugin"])' "$STUB/issues.json" >/dev/null \
    || fail "#22 was not labeled despite #20/#21/#23 refusals: $(cat "$STUB/issues.json")"
  jq -e '."20" == 10000 and ."21" == 10000 and ."23" == 10000 and (has("22") | not)' "$ST/issues-area-retry.json" >/dev/null \
    || fail "retry timestamps wrong: $(cat "$ST/issues-area-retry.json")"
  # Within the same hour (10000 + 3599), none of #20, #21, #23 is retried (zero label calls).
  : > "$STUB/label-calls"
  fx_in 'CONVEYOR_NOW=13599 asked > /dev/null && { [ -z "${areapid:-}" ] || wait "$areapid"; }'
  [ "$RC" = 0 ] || fail "asked failed during backoff (rc=$RC): $(cat "$T/$CASE/run.out")"
  [ ! -s "$STUB/label-calls" ] || fail "retried refused issues inside 1 hour: $(cat "$STUB/label-calls")"
  # At +3600 s with refusals cleared, all three are retried, labeled, and removed from issues-area-retry.json.
  rm -f "$STUB/label-fail-edit" "$STUB/label-fail-create" "$STUB/label-edit-cmd"
  fx_in 'CONVEYOR_NOW=13600 asked > /dev/null && { [ -z "${areapid:-}" ] || wait "$areapid"; }'
  [ "$RC" = 0 ] || fail "asked failed after backoff expired (rc=$RC): $(cat "$T/$CASE/run.out")"
  jq -e '
    (INDEX(.[]; .number)) as $by
    | ($by["20"].labels | map(.name)) == ["area:engine/foreman"]
    and ($by["21"].labels | map(.name)) == ["area:docs"]
    and ($by["23"].labels | map(.name)) == ["area:docs"]' "$STUB/issues.json" >/dev/null \
    || fail "#20/#21/#23 were not labeled after 1 hour: $(cat "$STUB/issues.json")"
  jq -e '. == {}' "$ST/issues-area-retry.json" >/dev/null \
    || fail "succeeded retries were not cleared: $(cat "$ST/issues-area-retry.json")"
}

# Bug it catches: the 1-hour backoff used batch start time instead of the time the write actually failed (E4).
t_areaissuesbackoff() {
  local iss tbatch twrite tfail
  iss=$(jq -cs '.' < <(areaput 35 "No path here."))
  setup "$iss"
  areasetmap
  areaghwrap
  printf 'area:plugin\n' > "$STUB/repo-labels"
  # Record the background worker's own batch start ($4 of _labelissues_run) and the time after the delayed failure
  # so a slow queue read before labelissuesbg starts cannot hide a batch-start regression.
  local body
  body=$(cat <<'EOF'
    unset CONVEYOR_NOW
    _orig_lir=$(declare -f _labelissues_run)
    eval "_orig_${_orig_lir}"
    _labelissues_run() { printf '%s\n' "$4" > "$STUB/batch-start"; _orig__labelissues_run "$@"; }
    gh_write() { sleep 2; printf '%s\n' "$EPOCHSECONDS" > "$STUB/fail-at"; echo "HTTP 502: Bad Gateway" >&2; return 1; } # sleep: advance real EPOCHSECONDS across the write so failure time differs from batch start
    asked > /dev/null && { [ -z "${areapid:-}" ] || wait "$areapid"; }
EOF
  )
  fx_in "$body"
  tbatch=$(cat "$STUB/batch-start")
  twrite=$(cat "$STUB/fail-at")
  tfail=$(jq -r '."35"' "$ST/issues-area-retry.json")
  [ "$twrite" -ge $((tbatch + 2)) ] \
    || fail "test precondition broken: write failed at $twrite, less than 2s after batch start $tbatch"
  [ "$tfail" -ge "$twrite" ] && [ "$tfail" -ge $((tbatch + 2)) ] \
    || fail "backoff recorded batch start ($tbatch) instead of failure time (write=$twrite, saved=$tfail): $(cat "$ST/issues-area-retry.json")"
  : > "$STUB/label-calls"
  fx_in "CONVEYOR_NOW=$((tfail + 3599)) asked > /dev/null && { [ -z \"\${areapid:-}\" ] || wait \"\$areapid\"; }"
  [ ! -s "$STUB/label-calls" ] || fail "retried #35 only 59m59s after failure: $(cat "$STUB/label-calls")"
  fx_in "CONVEYOR_NOW=$((tfail + 3600)) asked > /dev/null && { [ -z \"\${areapid:-}\" ] || wait \"\$areapid\"; }"
  jq -e '.[0].labels | map(.name) == ["area:plugin"]' "$STUB/issues.json" >/dev/null \
    || fail "#35 was not retried 1 hour after failure: $(cat "$STUB/issues.json")"
}

# Bug it catches: loop attempted writes with read-only GitHub credentials instead of skipping writes (E3).
t_areaissuesreadonly() {
  local iss err
  iss=$(jq -cs '.' < <(
    areaput 40 "No path here."
    areaput 41 "No path either."
  ))
  setup "$iss"
  areasetmap
  areaghwrap
  printf 'area:plugin\n' > "$STUB/repo-labels"
  # 1. Read-only repository role (viewerPermission: READ): zero label writes sent.
  printf 'READ\n' > "$STUB/viewer-permission"
  fx_in 'CONVEYOR_NOW=20000 asked > /dev/null && { [ -z "${areapid:-}" ] || wait "$areapid"; }'
  [ "$RC" = 0 ] || fail "asked failed with viewerPermission READ (rc=$RC): $(cat "$T/$CASE/run.out")"
  [ ! -s "$STUB/label-calls" ] || fail "sent label write with viewerPermission READ: $(cat "$STUB/label-calls")"
  [ "$(cat "$ST/issues-area-retry.json.perm")" = READ ] || fail "did not record READ viewerPermission"
  # 2. Write role with fine-grained read-only token returning Resource not accessible: stops batch on first 403 and pauses 1 h.
  printf 'WRITE\n' > "$STUB/viewer-permission"
  printf '40\n41\n' > "$STUB/label-fail-edit"
  printf 'HTTP 403: Resource not accessible by personal access token\n' > "$STUB/label-fail-edit-msg"
  fx_in 'CONVEYOR_NOW=20000 asked > /dev/null && { [ -z "${areapid:-}" ] || wait "$areapid"; }'
  [ "$RC" = 0 ] || fail "asked failed with read-only token (rc=$RC): $(cat "$T/$CASE/run.out")"
  [ ! -e "$ST/issues-area-retry.json.perm" ] || fail "stale READ perm file not cleared on WRITE"
  err=$(<"$T/$CASE/run.out")
  [[ $err == *"#40 could not be given the label area:plugin; pausing area labeling for 1 hour"*"Resource not accessible by personal access token"* ]] \
    || fail "missing pause log for read-only token: $err"
  [ "$(grep -c '^edit ' "$STUB/label-calls")" = 1 ] \
    || fail "did not stop batch after first permission refusal: $(cat "$STUB/label-calls")"
  jq -e '._noWrite == 20000' "$ST/issues-area-retry.json" >/dev/null \
    || fail "missing _noWrite pause timestamp: $(cat "$ST/issues-area-retry.json")"
  # Inside the hour, zero writes attempted.
  : > "$STUB/label-calls"
  fx_in 'CONVEYOR_NOW=23599 asked > /dev/null && { [ -z "${areapid:-}" ] || wait "$areapid"; }'
  [ ! -s "$STUB/label-calls" ] || fail "attempted write during 1-hour permission pause: $(cat "$STUB/label-calls")"
  # After the hour with write access restored, both issues get labeled and _noWrite is cleared.
  rm -f "$STUB/label-fail-edit" "$STUB/label-fail-edit-msg"
  fx_in 'CONVEYOR_NOW=23600 asked > /dev/null && { [ -z "${areapid:-}" ] || wait "$areapid"; }'
  jq -e 'all(.[]; (.labels | map(.name)) == ["area:plugin"])' "$STUB/issues.json" >/dev/null \
    || fail "issues not labeled after permission pause expired: $(cat "$STUB/issues.json")"
  jq -e '. == {}' "$ST/issues-area-retry.json" >/dev/null \
    || fail "_noWrite was not cleared after writes succeeded: $(cat "$ST/issues-area-retry.json")"
  # 3. TRIAGE access: an earlier successful edit in the same batch must not clear _noWrite after a later 403 on label create.
  iss=$(jq -cs '.' < <(
    areaput 42 "No path here."
    areaput 43 "Touches docs/commands.md"
  ))
  printf '%s\n' "$iss" > "$STUB/issues.json"
  printf 'TRIAGE\n' > "$STUB/viewer-permission"
  printf 'area:plugin\n' > "$STUB/repo-labels"
  printf 'area:docs\n' > "$STUB/label-fail-create"
  printf 'HTTP 403: Resource not accessible by integration\n' > "$STUB/label-fail-create-msg"
  : > "$STUB/label-calls"
  fx_in 'CONVEYOR_NOW=25000 asked > /dev/null && { [ -z "${areapid:-}" ] || wait "$areapid"; }'
  [ "$RC" = 0 ] || fail "asked failed with TRIAGE refusal after success (rc=$RC): $(cat "$T/$CASE/run.out")"
  jq -e 'any(.[]; .number == 42 and (.labels | map(.name)) == ["area:plugin"])' "$STUB/issues.json" >/dev/null \
    || fail "test precondition broken: #42 did not succeed before #43 refused: $(cat "$STUB/issues.json")"
  jq -e '._noWrite == 25000 and ."43" == 25000' "$ST/issues-area-retry.json" >/dev/null \
    || fail "earlier success cleared _noWrite after later 403: $(cat "$ST/issues-area-retry.json")"
  : > "$STUB/label-calls"
  fx_in 'CONVEYOR_NOW=28599 asked > /dev/null && { [ -z "${areapid:-}" ] || wait "$areapid"; }'
  [ ! -s "$STUB/label-calls" ] || fail "retried writes within 1 hour after TRIAGE 403 following earlier success: $(cat "$STUB/label-calls")"
}

# Bug it catches: a project with no labels.areaPaths must send zero label reads or writes on open-issue read.
t_areaissuesnomap() {
  local iss
  iss=$(jq -cs '.' < <(areaput 30 "Touches conveyor/foreman/main.py"))
  setup "$iss"
  tune 'del(.labels.areaPaths)'
  areaghwrap
  fx_in 'asked > /dev/null && { [ -z "${areapid:-}" ] || wait "$areapid"; }'
  [ "$RC" = 0 ] || fail "asked failed with no areaPaths (rc=$RC): $(cat "$T/$CASE/run.out")"
  [ ! -e "$STUB/label-calls" ] || fail "label calls sent without labels.areaPaths: $(cat "$STUB/label-calls")"
  jq -e '.[0].labels == []' "$STUB/issues.json" >/dev/null || fail "labels changed without map: $(cat "$STUB/issues.json")"
}

# Bug it catches: loop read must cap writes at 20 issues per read; heals areas runs through the same labelissues()
# with no cap and creates every missing label of the map (stopping with no issue labeled if one cannot be created).
t_areaissuescap() {
  local iss i
  iss=$(for i in $(seq 1 25); do areaput "$i" "Body $i"; done | jq -cs '.')
  setup "$iss"
  areasetmap
  areaghwrap
  printf 'area:plugin\n' > "$STUB/repo-labels"
  fx_in 'asked > /dev/null && { [ -z "${areapid:-}" ] || wait "$areapid"; }'
  [ "$RC" = 0 ] || fail "first capped asked failed (rc=$RC): $(cat "$T/$CASE/run.out")"
  [ "$(grep -c '^edit ' "$STUB/label-calls")" = 20 ] || fail "first read did not cap at 20 edits: $(cat "$STUB/label-calls")"
  : > "$STUB/label-calls"
  fx_in 'asked > /dev/null && { [ -z "${areapid:-}" ] || wait "$areapid"; }'
  [ "$RC" = 0 ] || fail "second capped asked failed (rc=$RC): $(cat "$T/$CASE/run.out")"
  [ "$(grep -c '^edit ' "$STUB/label-calls")" = 5 ] || fail "second read did not label remaining 5: $(cat "$STUB/label-calls")"
  # heals areas uses the same function with no cap and ensures every missing map label exists (and fails cleanly if one fails).
  iss=$(for i in $(seq 1 22); do areaput "$i" "Body $i"; done | jq -cs '.')
  printf '%s\n' "$iss" > "$STUB/issues.json"
  : > "$STUB/label-calls"
  printf 'area:docs\n' > "$STUB/label-fail-create"
  fx_in 'healsareas'
  [ "$RC" != 0 ] || fail "healsareas succeeded despite label create failure: $(cat "$T/$CASE/run.out")"
  ! grep -q '^edit ' "$STUB/label-calls" || fail "healsareas edited issues after label create failed: $(cat "$STUB/label-calls")"
  rm -f "$STUB/label-fail-create"
  : > "$STUB/label-calls"
  fx_in 'healsareas'
  [ "$RC" = 0 ] || fail "healsareas failed (rc=$RC): $(cat "$T/$CASE/run.out")"
  [ "$(grep -c '^edit ' "$STUB/label-calls")" = 22 ] || fail "healsareas did not label all 22 issues: $(cat "$STUB/label-calls")"
  grep -q '^create area:docs$' "$STUB/label-calls" || fail "healsareas did not create missing map label area:docs: $(cat "$STUB/label-calls")"
  grep -qF '22 open issues given an area label' "$T/$CASE/run.out" || fail "healsareas summary wrong: $(cat "$T/$CASE/run.out")"
}

# Bug it catches: an unlabeled issue past the 20-issue batch cap whose body maps to a Never build area could be picked
# before its area label reached the saved queue.
t_areaissuesnever() {
  local iss i pickout pickissue
  iss=$(
    for i in $(seq 1 20); do areaput "$i" "Body $i"; done
    areaput 25 "Touches docs/commands.md"
    areaput 26 "Touches docs/commands.md but explicitly labeled." "area:plugin"
  )
  iss=$(jq -cs '.' <<<"$iss")
  setup "$iss"
  areasetmap
  areaghwrap
  printf 'area:plugin\narea:docs\n' > "$STUB/repo-labels"
  printf '{"held":[],"startSeen":[],"released":{},"order":[25,26],"rules":{"never":["area:docs"]}}\n' > "$ST/control.json"
  fx_in '
    CONVEYOR_NOW=40000 asked > /dev/null || exit 1
    [ -z "${areapid:-}" ] || wait "$areapid"
    cur=$(cat "$ST/issues.json")
    upnext "$cur" "" all > "$T/$CASE/upnext.json"
    echo "PICKED:$(locked pick "" "" "$cur")"
  '
  [ "$RC" = 0 ] || fail "asked/pick failed (rc=$RC): $(cat "$T/$CASE/run.out")"
  # #25 stays unlabeled in this batch (20 earlier unlabeled issues filled the cap).
  jq -e 'any(.[]; .number == 25 and .labels == [])' "$ST/issues.json" >/dev/null \
    || fail "test precondition broken: #25 was already labeled: $(cat "$ST/issues.json")"
  pickout=$(sed -n 's/^PICKED://p' "$T/$CASE/run.out")
  pickout=${pickout%%$'\n'*}
  read -r _ pickissue _ <<<"$pickout"
  [[ $pickissue =~ ^[0-9]+$ ]] && [ "$pickissue" = 26 ] \
    || fail "expected picker to skip unlabeled Never build #25 and pick explicit area:plugin #26, got: $pickout"
  jq -e 'any(.[]; .number == 25 and .rule == "area:docs") and any(.[]; .number == 26 and .rule == null)' "$T/$CASE/upnext.json" >/dev/null \
    || fail "upnext rules wrong: $(cat "$T/$CASE/upnext.json")"
}

# Bug it catches: killing the background label worker mid-batch (as issuesend() does on restart) dropped earlier
# refusals because $ISSUESAREA was only written after the whole batch finished.
t_areaissueskill() {
  local iss es er
  iss=$(jq -cs '.' < <(
    areaput 50 "Touches conveyor/foreman/main.py"
    areaput 51 "Touches conveyor/lib/areas.sh"
  ))
  setup "$iss"
  areasetmap
  areaghwrap
  printf 'area:engine/foreman\narea:engine\n' > "$STUB/repo-labels"
  printf '50\n' > "$STUB/label-fail-edit"
  ev_open edit51start && es=$evp
  ev_open edit51rel && er=$evp
  cat > "$STUB/label-edit-cmd" <<EOF
if [ "\$n" = 51 ] && [ ! -e "\$STUB/edit51-once" ]; then
  : > "\$STUB/edit51-once"
  printf '1\n' > $(printf %q "$es")
  read -r _ < $(printf %q "$er")
fi
EOF
  fx_in '
    CONVEYOR_NOW=30000 asked > /dev/null || exit 1
    ev_wait edit51start 20 || { echo "edit 51 never started" >&2; exit 2; }
    [ -n "${areapid:-}" ] || { echo "no background worker pid" >&2; exit 3; }
    kill -KILL "$areapid" 2>/dev/null || :
    ev_signal edit51rel
    wait "$areapid" 2>/dev/null || :
    areapid=""
  '
  [ "$RC" = 0 ] || fail "setup/kill failed (rc=$RC): $(cat "$T/$CASE/run.out")"
  jq -e '."50" == 30000' "$ST/issues-area-retry.json" >/dev/null \
    || fail "refusal of #50 was not persisted before #51 started: $(cat "$ST/issues-area-retry.json" 2>&1)"
  rm -f "$STUB/label-edit-cmd" "$STUB/label-fail-edit"
  : > "$STUB/label-calls"
  fx_in 'CONVEYOR_NOW=33599 asked > /dev/null && { [ -z "${areapid:-}" ] || wait "$areapid"; }'
  [ "$RC" = 0 ] || fail "post-restart asked failed (rc=$RC): $(cat "$T/$CASE/run.out")"
  ! grep -q '^edit 50 ' "$STUB/label-calls" \
    || fail "restarted reader retried refused #50 within the same hour: $(cat "$STUB/label-calls")"
}
