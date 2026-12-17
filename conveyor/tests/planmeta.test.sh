#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 240
# Engine cases: non-runner planner metadata, purge and title cases (`conveyor.sh plan rename|archive|purge|list`).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/planfile.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/plan.sh"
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
