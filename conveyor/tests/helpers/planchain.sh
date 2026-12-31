# SPDX-License-Identifier: Apache-2.0
# Stage-checkpoint helpers for planchain.test.sh: saves and restores lock-serialized template() copies of completed
# plan states (started, choices_raw, choices_picked, mockup_stored, draft_ready), starts draft turns from
# mockup_stored, and seeds draft answers directly through plandraftsave() without a model turn.

# <dest>: save the current completed plan ($PCID and spend ledger, without locks or filing journals) into a template.
pc_save() {
  mkdir -p "$1/plans" && chmod 700 "$1/plans" \
    && printf '%s\n' "$PCID" > "$1/id" \
    && cp -a "$ST/plans/$PCID" "$1/plans/$PCID" \
    && rm -rf "$1/plans/$PCID/lock" "$1/plans/$PCID/filing" \
    && { [ ! -f "$ST/plans/spend.jsonl" ] || cp -a "$ST/plans/spend.jsonl" "$1/plans/spend.jsonl"; } \
    && rm -rf "$1/_build" || fail "the plan checkpoint could not be kept"
}
# <started|choices_raw|choices_picked|mockup_stored|draft_ready>: copy a lock-serialized template checkpoint of a real
# completed plan state into the current case's $ST/plans and set PCID.
pc_restore() {
  local ck=$1
  [[ $ck =~ ^(started|choices_raw|choices_picked|mockup_stored|draft_ready)$ ]] || fail "pc_restore: unknown checkpoint '$ck'"
  if [ ! -e "$FIXTURE.pc_$ck" ]; then
    { flock 9 && template "pc_$ck" "pc_make_$ck" 9>&-; } 9>"$FIXTURE.pc_$ck.lock" || fail "the $ck checkpoint could not be made"
  fi
  { IFS= read -r PCID < "$FIXTURE.pc_$ck/id" && [ -n "$PCID" ]; } || fail "the $ck checkpoint has no plan id"
  rm -rf "$ST/plans" && mkdir -p "$ST/plans" && chmod 700 "$ST/plans" \
    && cp -a "$FIXTURE.pc_$ck/plans/." "$ST/plans/" \
    || fail "the $ck checkpoint could not be copied"
}
# <dest> <checkpoint>: build a completed plan checkpoint in an isolated scratch case and save it into <dest>.
pc_build() (
  T=${1%/*} CASE=${1##*/}/_build
  export XDG_CONFIG_HOME=$1/_build/config
  unset GH_REPO CONVEYOR_NOW
  case $2 in
    started) pc_setup; pc_start ;;
    choices_raw) pc_setup; pc_restore started; pc_step_choices ;;
    choices_picked) pl_setup_nohost; pc_restore choices_raw; pc_pick_choices ;;
    mockup_stored) pl_setup_nohost; pf_bodies; pc_restore choices_picked
      loop plan artifact "$PCID" mockup v1 "$T/$CASE/ui.html" > /dev/null || fail "mockup v1 could not be stored" ;;
    draft_ready) pc_setup; pc_restore mockup_stored
      loop plan draft "$PCID" || fail "plan draft failed"
      pl_wait "$PCID" 'done' ;;
    *) fail "pc_build: unknown checkpoint '$2'" ;;
  esac
  pc_save "$1"
)
pc_make_started() { pc_build "$1" started; }
pc_make_choices_raw() { pc_build "$1" choices_raw; }
pc_make_choices_picked() { pc_build "$1" choices_picked; }
pc_make_mockup_stored() { pc_build "$1" mockup_stored; }
pc_make_draft_ready() { pc_build "$1" draft_ready; }
# <body 2> <body 3> [<jq filter>]: restore mockup_stored and start the draft with the two children of PFB1.
pc_draft() {
  pc_restore mockup_stored
  pf_batch_write "$@"
  pl_draft "$(jq -c .issues "$T/$CASE/batch.json")"
  loop plan draft "$PCID" || fail "plan draft failed"
}
# [<jq filter>]: restore draft_ready and save the draft from $T/$CASE/plan.md and batch.json via plandraftsave(),
# skipping a model turn while exercising real item placement and filing checks.
pc_seed_draft() {
  local run cmd
  pc_restore draft_ready
  pf_batch_write "$PFB2" "$PFB3" "${1:-.}"
  pl_draft "$(jq -c .issues "$T/$CASE/batch.json")" "$T/$CASE/draft.ans"
  run=$(pl_rec "$PCID" '.run + 1')
  # shellcheck disable=SC2016 # expanded inside fx_in
  printf -v cmd '. "$HERE/lib/issueform.sh" && . "$HERE/lib/planrun.sh" && . "$HERE/lib/planreview.sh" && . "$HERE/commands/plan-file.sh" && plandraftsave %q %q "$(<%q)" 0' \
    "$PCID" "$run" "$T/$CASE/draft.ans"
  fx_in "$cmd"
  [ "$RC" = 0 ] || fail "pc_seed_draft failed (exit $RC): $(cat "$T/$CASE/run.out")"
}
