#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 240
# Engine cases: attaching, replacing, reading and reviewing plan spec artifacts, and plans made from a spec with their first
# turn (`conveyor.sh plan spec | read-spec | artifact ... spec | seed`).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/planfile.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/plan.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/planreview.sh"

ps_read_ok() {
  loop plan read-spec "$PFID" 2>"$T/$CASE/err"
}

# Bug it catches: plan spec lost exact bytes/metadata or bumped planRev twice, read-spec dropped required keys or read
# stale metadata, or spec/spec.md leaked into decision enumeration.
t_planspecattachread() {
  local rev spec1 spec2 sha1 sha2 b1 b2 out decs
  pl_bare
  rev=$(pl_rec "$PFID" .planRev)
  spec1=$T/$CASE/feature.md
  spec2=$T/$CASE/stdin.md
  printf '# Feature Spec\n\nKeep exact line endings.\n\n' > "$spec1"
  sha1=$(p_sha256 < "$spec1")
  b1=$(wc -c < "$spec1" | tr -d '[:space:]')

  out=$(loop plan spec "$PFID" --rev "$rev" --name feature.md --source-path docs/feature.md --source-session sess-1 "$spec1") \
    || fail "plan spec attach failed: $out"
  [ "$out" = "Spec updated · rev $((rev + 1))" ] || fail "unexpected attach message: $out"
  [ "$(pl_rec "$PFID" .planRev)" = "$((rev + 1))" ] || fail "planRev did not bump by 1"
  cmp -s "$spec1" "$ST/plans/$PFID/artifacts/spec/spec.md" || fail "stored spec bytes differed from input"
  jq -e --arg s "$sha1" --argjson b "$b1" '
    .spec.name == "feature.md" and .spec.sha256 == $s and .spec.bytes == $b
    and (.spec.updatedAt | type == "string" and test("^[0-9]{4}-[0-9]{2}-[0-9]{2}T"))
    and .spec.sourcePath == "docs/feature.md" and .spec.sourceSessionId == "sess-1"
  ' "$ST/plans/$PFID/plan.json" >/dev/null || fail "plan.json spec metadata wrong: $(pl_rec "$PFID" .spec)"

  out=$(ps_read_ok) || fail "plan read-spec failed: $(cat "$T/$CASE/err")"
  jq -e --arg s "$sha1" --argjson b "$b1" --rawfile md "$spec1" '
    (keys | sort) == ["bytes","markdown","name","sha256","sourcePath","sourceSessionId","updatedAt"]
    and .name == "feature.md" and .sha256 == $s and .bytes == $b
    and .sourcePath == "docs/feature.md" and .sourceSessionId == "sess-1" and .markdown == $md
  ' <<<"$out" >/dev/null || fail "read-spec payload wrong: $out"

  # Replace via stdin without optional metadata flags: old sourcePath/sourceSessionId must not leak onto the new spec.
  printf '# Replaced Spec\nNo trailing newline' > "$spec2"
  sha2=$(p_sha256 < "$spec2")
  b2=$(wc -c < "$spec2" | tr -d '[:space:]')
  out=$(loop plan spec "$PFID" --rev "$((rev + 1))" - < "$spec2") || fail "plan spec stdin replace failed: $out"
  [ "$out" = "Spec updated · rev $((rev + 2))" ] || fail "unexpected replace message: $out"
  cmp -s "$spec2" "$ST/plans/$PFID/artifacts/spec/spec.md" || fail "stdin replace did not preserve bytes without trailing newline"
  jq -e '(.spec | has("sourcePath") | not) and (.spec | has("sourceSessionId") | not) and .spec.name == "spec.md"' \
    "$ST/plans/$PFID/plan.json" >/dev/null || fail "stale optional metadata remained in plan.json: $(pl_rec "$PFID" .spec)"
  out=$(ps_read_ok) || fail "plan read-spec after replace failed: $(cat "$T/$CASE/err")"
  jq -e --arg s "$sha2" --argjson b "$b2" --rawfile md "$spec2" '
    .name == "spec.md" and .sha256 == $s and .bytes == $b
    and .sourcePath == null and .sourceSessionId == null and .markdown == $md
  ' <<<"$out" >/dev/null || fail "read-spec after replace wrong: $out"

  # Decision enumeration stays strictly scoped to artifacts/decision/.
  decs=$(loop plan list | jq -c '.[0].decisionNames')
  [ "$decs" = '[]' ] || fail "spec.md leaked into plan list decisionNames: $decs"
  fx_in '. "$HERE/lib/planrun.sh" && plandecnames "$ST/plans/'"$PFID"'"'
  [ "$RC" = 0 ] && [ -z "$(cat "$T/$CASE/run.out")" ] || fail "spec.md leaked into plandecnames: $(cat "$T/$CASE/run.out")"
}

# Bug it catches: changing spec/spec.md left batchFresh true or review round fresh, identical bytes bumped planRev or
# invalidated review/draft, or trailing-newline differences were treated as identical.
t_planspecstale() {
  local rev spec out msha
  pf_setup
  pf_recorddraft
  pf_round '[]'
  spec=$T/$CASE/spec.md
  printf '# Plan Spec\n\nAlpha\n' > "$spec"
  rev=$(pl_rec "$PFID" .planRev)

  loop plan list | jq -e '.[0] | .batchFresh == true and .saved.review == true and .round.stale == false' >/dev/null \
    || fail "fixture did not start fresh: $(loop plan list | jq -c '.[0] | {batchFresh, saved, stale: .round.stale}')"

  # Attaching a spec bumps planRev, flips batchFresh to false, and marks round 1 stale by change.
  out=$(loop plan spec "$PFID" --rev "$rev" "$spec") || fail "attach failed: $out"
  rev=$((rev + 1))
  [ "$out" = "Spec updated · rev $rev" ] || fail "unexpected output: $out"
  loop plan list | jq -e --argjson r "$rev" '.[0] | .planRev == $r and .batchFresh == false and .saved.review == false
    and .round.stale == true and .round.staleBy == "change" and (.round.staleWhy | contains("spec spec.md"))' >/dev/null \
    || fail "spec attach did not invalidate draft and review: $(loop plan list | jq -c '.[0] | {planRev, batchFresh, saved, round: (.round | {stale, staleBy, staleWhy})}')"

  # Re-record draft and review round so spec/spec.md is hashed into the round key and round 1 is fresh.
  pf_recorddraft
  pf_round '[]'
  msha=$(p_sha256 < "$spec")
  fx_in '. "$HERE/lib/planspec.sh" && . "$HERE/lib/planreview.sh" && prvmanifest "$ST/plans/'"$PFID"'/artifacts"'
  [ "$RC" = 0 ] && jq -e --arg s "$msha" 'any(.[]; .artifact == "spec/spec.md" and .sha256 == $s)' "$T/$CASE/run.out" >/dev/null \
    || fail "prvmanifest omitted spec/spec.md: $(cat "$T/$CASE/run.out")"
  loop plan list | jq -e '.[0] | .batchFresh == true and .saved.review == true and .round.stale == false' >/dev/null \
    || fail "re-recorded draft/review with spec did not become fresh"

  # Identical bytes are a clean no-op (even if --name differs).
  out=$(loop plan spec "$PFID" --rev "$rev" --name other.md "$spec") || fail "identical spec failed: $out"
  [ "$out" = "Spec unchanged · rev $rev" ] || fail "unexpected no-op output: $out"
  loop plan list | jq -e --argjson r "$rev" '.[0] | .planRev == $r and .batchFresh == true and .saved.review == true
    and .round.stale == false and .spec.name == "spec.md"' >/dev/null \
    || fail "identical spec changed plan state"

  # Bug it catches: a source given with identical bytes was dropped, or saving it made the draft and review stale. With no
  # source given, or the same one, the saved one stays. A new source that kept planRev let a second update based on the old
  # revision replace it.
  out=$(loop plan spec "$PFID" --rev "$rev" --name login.md --source-path /w/login.md --source-session ct-1 "$spec") \
    || fail "identical spec with a source failed: $out"
  ! loop plan spec "$PFID" --rev "$rev" --name login.md --source-path /w/other.md "$spec" > /dev/null 2>&1 \
    || fail "an update at planRev $rev replaced a newer source"
  rev=$((rev + 1))
  [ "$out" = "Spec source updated · rev $rev" ] || fail "unexpected output for a new source: $out"
  [ "$(loop plan spec "$PFID" --rev "$rev" "$spec")" = "Spec unchanged · rev $rev" ] || fail "identical spec with no source was a change"
  out=$(loop plan spec "$PFID" --rev "$rev" --name login.md --source-path /w/login.md --source-session ct-1 "$spec")
  [ "$out" = "Spec unchanged · rev $rev" ] || fail "the same source again was a change: $out"
  loop plan read-spec "$PFID" | jq -e --arg s "$msha" '.name == "login.md" and .sourcePath == "/w/login.md" and .sourceSessionId == "ct-1"
    and .sha256 == $s and .updatedAt != null' > /dev/null || fail "the source of an identical spec was not saved: $(loop plan read-spec "$PFID")"
  loop plan list | jq -e --argjson r "$rev" '.[0] | .planRev == $r and .batchFresh == true and .round.stale == false' > /dev/null \
    || fail "a new source made the draft or review stale"

  # Trailing-newline difference is a content change (cmp -s, not bash $(<...)).
  printf '# Plan Spec\n\nAlpha\n\n' > "$spec"
  out=$(loop plan spec "$PFID" --rev "$rev" "$spec") || fail "newline change failed: $out"
  rev=$((rev + 1))
  [ "$out" = "Spec updated · rev $rev" ] || fail "trailing-newline change was ignored: $out"
  loop plan list | jq -e --argjson r "$rev" '.[0] | .planRev == $r and .batchFresh == false and .saved.review == false
    and .round.stale == true and .round.staleBy == "change"' >/dev/null \
    || fail "trailing-newline change did not mark draft and review stale"
}

# Bugs it catches: a changed spec left a batch saved by hand (no draftOf) fresh, so preflight took it; preflight blamed
# a decision or mockup when only the spec changed; a batch saved again for the new spec, or a draft that gave the same
# batch again, stayed stale; and the earlier spec put back made a batch of either kind fresh with no new batch saved.
t_planspechandbatch() {
  local spec d
  pf_setup
  d=$ST/plans/$PFID
  spec=$T/$CASE/spec.md
  printf '# Plan Spec\n' > "$spec"
  [ "$(pl_rec "$PFID" .draftOf)" = null ] && [ "$(loop plan list | jq -c '.[0].batchFresh')" = true ] || fail "the fixture is not a fresh batch saved by hand"
  loop plan spec "$PFID" "$spec" > /dev/null || fail "attach failed"
  [ "$(loop plan list | jq -c '.[0].batchFresh')" = false ] || fail "an attached spec left a batch saved by hand fresh"
  loop plan preflight "$PFID" > "$T/$CASE/out" 2>&1; [ $? = 2 ] && grep -qF 'A decision, mockup or spec changed since the draft.' "$T/$CASE/out" \
    || fail "preflight did not refuse the batch for its changed spec: $(cat "$T/$CASE/out")"
  pf_batch_put "$PFB2 " "$PFB3"
  [ "$(loop plan list | jq -c '.[0].batchFresh')" = true ] || fail "a batch saved after the spec is not fresh"
  printf '# Plan Spec 2\n' > "$spec"
  loop plan spec "$PFID" "$spec" > /dev/null || fail "replace failed"
  [ "$(loop plan list | jq -c '.[0].batchFresh')" = false ] || fail "a replaced spec left a batch saved by hand fresh"
  printf '# Plan Spec\n' > "$spec"
  loop plan spec "$PFID" "$spec" > /dev/null || fail "restore failed"
  [ "$(loop plan list | jq -c '.[0].batchFresh')" = false ] || fail "the earlier spec put back made a batch saved by hand fresh"

  # A draft turn of this spec gives the plan and the batch already saved.
  { printf '````plan\n%s\n````\n\n```issues\n' "$(<"$d/artifacts/decision/plan")" && jq -c .issues "$d/artifacts/decision/batch" && printf '```\n'; } > "$T/$CASE/answer"
  # shellcheck disable=SC2016 # expanded in fx_in
  fx_in '. "$HERE/lib/issueform.sh" && . "$HERE/lib/planrun.sh" && . "$HERE/lib/planreview.sh" && . "$HERE/commands/plan-file.sh" || exit 1
    of=$(plandraftof '"$PFID"') && planwrite '"$PFID"' ".draftFrom = {of: \$of, mockup: \"ui\"}" --arg of "$of" \
      && plandraftsave '"$PFID"' 1 "$(<"$T/$CASE/answer")" 0.1'
  [ "$RC" = 0 ] && [ "$(loop plan list | jq -c '.[0].batchFresh')" = true ] || fail "a new draft with the same batch is not fresh: $(cat "$T/$CASE/run.out")"
  printf '# Plan Spec 2\n' | loop plan spec "$PFID" - > /dev/null && loop plan spec "$PFID" "$spec" > /dev/null || fail "replace and restore failed"
  [ "$(loop plan list | jq -c '.[0].batchFresh')" = false ] || fail "the earlier spec put back made a generated draft fresh"
}

# Bug it catches: a failed record write published the new spec bytes at the old revision, and the same command again
# printed "Spec unchanged" and never saved the metadata, the revision or the stale review. A failed round write made the
# spec still in place unreadable, and left its draft fresh for a filing. After it, the spec still in place attached again
# bumped planRev and marked the review stale.
t_planspecwritefail() {
  local d rev old new was
  pf_setup
  pf_round '[]'
  d=$ST/plans/$PFID old=$T/$CASE/old.md new=$T/$CASE/new.md
  printf '# Old\n' > "$old"
  printf '# New\n' > "$new"
  loop plan spec "$PFID" "$old" > /dev/null || fail "attach failed"
  pf_batch_put "$PFB2 " "$PFB3"
  pf_round '[]'
  [ "$(loop plan list | jq -c '.[0].batchFresh')" = true ] || fail "the fixture has no fresh batch"
  rev=$(pl_rec "$PFID" .planRev) was=$(cat "$d/plan.json" "$d/reviews/1/round.json")

  # The record cannot be written: nothing changes, and the same command then completes.
  # shellcheck disable=SC2016 # expanded in fx_in
  fx_in '. "$HERE/lib/planrun.sh" && . "$HERE/lib/planreview.sh" || exit 1
    planwrite() { return 1; }
    plancmd spec '"$PFID --rev $rev $new"
  [ "$RC" = 1 ] || fail "a failed record write gave exit $RC: $(cat "$T/$CASE/run.out")"
  cmp -s "$old" "$d/artifacts/spec/spec.md" && [ "$(cat "$d/plan.json" "$d/reviews/1/round.json")" = "$was" ] && [ "$(ls -A "$d/artifacts/spec")" = spec.md ] \
    || fail "a failed record write changed the spec, the record or the review: $(ls -A "$d/artifacts/spec") $(cat "$d/plan.json")"

  # The round cannot be written after the record was: read-spec gives the old text with its own metadata, and the draft
  # is refused.
  # shellcheck disable=SC2016 # expanded in fx_in
  fx_in '. "$HERE/lib/planrun.sh" && . "$HERE/lib/planreview.sh" || exit 1
    prvsave() { return 1; }
    plancmd spec '"$PFID --rev $rev $new"
  [ "$RC" = 1 ] && cmp -s "$old" "$d/artifacts/spec/spec.md" || fail "a failed round write gave exit $RC or published the spec: $(cat "$T/$CASE/run.out")"
  ps_read_ok | jq -e '.name == "old.md" and .markdown == "# Old\n"' > /dev/null || fail "a failed update made the old spec unreadable: $(cat "$T/$CASE/err")"
  loop plan preflight "$PFID" > "$T/$CASE/out" 2>&1; [ $? = 2 ] && grep -qF 'A decision, mockup or spec changed since the draft.' "$T/$CASE/out" \
    || fail "preflight took the draft after a failed update: $(cat "$T/$CASE/out")"

  # The spec still in place attached again changes neither the revision nor the review, and is the record's spec again.
  rev=$(pl_rec "$PFID" .planRev) was=$(cat "$d/reviews/1/round.json")
  [ "$(loop plan spec "$PFID" --rev "$rev" "$old")" = "Spec unchanged · rev $rev" ] || fail "the same bytes after a failed update were taken as a change"
  [ "$(pl_rec "$PFID" .planRev)" = "$rev" ] && [ "$(cat "$d/reviews/1/round.json")" = "$was" ] && [ "$(jq -r .stale <<<"$was")" != true ] \
    || fail "the same bytes after a failed update changed the revision or the review: $(cat "$d/plan.json" "$d/reviews/1/round.json")"
  loop plan list | jq -e '.[0].spec.name == "old.md"' > /dev/null || fail "the record kept the spec that was never stored: $(pl_rec "$PFID" .spec)"

  # The command ends right after the record write: the next command takes the replacement back, and the same command again
  # finishes it.
  # shellcheck disable=SC2016 # expanded in fx_in
  fx_in '. "$HERE/lib/planrun.sh" && . "$HERE/lib/planreview.sh" || exit 1
    prvstale() { exit 7; }
    plancmd spec '"$PFID --rev $rev $new"
  [ "$RC" = 7 ] && [ "$(pl_rec "$PFID" .spec.name)" = new.md ] || fail "the update did not stop after the record write: exit $RC, $(cat "$d/plan.json")"
  ps_read_ok | jq -e '.name == "old.md" and .markdown == "# Old\n"' > /dev/null || fail "a stopped update made the old spec unreadable: $(cat "$T/$CASE/err")"
  rev=$((rev + 1))
  [ "$(loop plan spec "$PFID" --rev "$rev" "$new")" = "Spec updated · rev $((rev + 1))" ] || fail "the same command again did not finish the update"
  ps_read_ok | jq -e '.name == "new.md" and .markdown == "# New\n"' > /dev/null || fail "read-spec after the retry is wrong: $(cat "$T/$CASE/err")"
  [ "$(jq -r .stale "$d/reviews/1/round.json")" = true ] || fail "the retry left the review fresh"
}

# Bug it catches: after a finished replacement, the earlier spec put back by hand and attached again printed "Spec
# unchanged", and the newer spec's draft and review stayed fresh; or a stop before that review was stale left it fresh.
t_planspechandrestore() {
  local d rev old
  pf_setup
  d=$ST/plans/$PFID old=$T/$CASE/old.md
  printf '# Old\n' > "$old"
  loop plan spec "$PFID" "$old" > /dev/null && printf '# New\n' | loop plan spec "$PFID" - > /dev/null || fail "attach and replace failed"
  pf_batch_put "$PFB2 " "$PFB3"
  pf_round '[]'
  loop plan list | jq -e '.[0] | .batchFresh == true and .round.stale == false' > /dev/null || fail "the fixture has no fresh batch and review"
  cp "$old" "$d/artifacts/spec/spec.md"
  rev=$(pl_rec "$PFID" .planRev)

  # The review cannot be marked stale: the bytes are in place already, so only the next command can finish this.
  # shellcheck disable=SC2016 # expanded in fx_in
  fx_in '. "$HERE/lib/planrun.sh" && . "$HERE/lib/planreview.sh" || exit 1
    prvsave() { return 1; }
    plancmd spec '"$PFID --rev $rev $old"
  [ "$RC" = 1 ] || fail "a failed round write gave exit $RC: $(cat "$T/$CASE/run.out")"
  [ "$(loop plan spec "$PFID" "$old")" = "Spec unchanged · rev $((rev + 1))" ] || fail "the earlier spec put back did not add 1 to planRev: $(cat "$d/plan.json")"
  loop plan list | jq -e '.[0] | .batchFresh == false and .round.stale == true and .spec.name == "old.md"' > /dev/null \
    || fail "the newer spec's draft or review stayed fresh: $(cat "$d/plan.json" "$d/reviews/1/round.json")"
}

# Bug it catches: plan copy dropped the spec file or its metadata, or followed a linked spec folder.
t_planspeccopy() {
  local d id was
  pl_bare
  d=$ST/plans/$PFID
  echo '{"role":"assistant","text":"Reply","run":1}' > "$d/messages.jsonl"
  printf '# Copied\n' | loop plan spec "$PFID" --name copied.md --source-path docs/copied.md --source-session s1 - > /dev/null || fail "attach failed"
  was=$(ps_read_ok) || fail "read-spec failed: $(cat "$T/$CASE/err")"
  id=$(printf 'New' | loop plan copy "$PFID" --rev "$(pl_rec "$PFID" .planRev)" -) || fail "copy refused"
  [ "$(loop plan read-spec "$id")" = "$was" ] || fail "the copy has another spec: $(cat "$ST/plans/$id/plan.json")"
  mv "$d/artifacts/spec" "$T/$CASE/spec" && ln -s "$T/$CASE/spec" "$d/artifacts/spec" || fail "the link could not be made"
  printf 'New' | loop plan copy "$PFID" --rev "$(pl_rec "$PFID" .planRev)" - > /dev/null 2>&1; [ $? = 2 ] || fail "copied a linked spec folder"
}

# Bug it catches: reviewer quotes referencing spec/spec.md were rejected by PRVOK or failed prvquotes() matching.
t_planspecreviewquote() {
  local spec rev
  pr_setup
  spec=$T/$CASE/spec.md
  printf '# Spec\n\nKeep the checkout read-only.\n' > "$spec"
  rev=$(pl_rec "$PRID" .planRev)
  loop plan spec "$PRID" --rev "$rev" "$spec" >/dev/null || fail "plan spec failed"
  # The review takes only a batch saved with this spec.
  jq '.issues[0].title = "a with the spec"' "$ST/plans/$PRID/artifacts/decision/batch" > "$T/$CASE/batch" || fail "the batch could not be written"
  pf_put --id "$PRID" decision batch "$T/$CASE/batch"
  pr_review '{"findings":[{"severity":"P2","title":"Read-only note","detail":"Check spec","quotes":[{"artifact":"spec/spec.md","anchor":"Keep the checkout read-only."}]}]}'
  [ "$(pr_round 1 '.state')" = '"done"' ] && [ "$(pr_round 1 '.findings[0].quoteMatch')" = '"verified"' ] \
    || fail "spec quote was not verified: $(pr_round 1 .)"
  cmp -s "$spec" "$ST/plans/$PRID/reviews/1/packet/artifacts/spec/spec.md" \
    || fail "plan review packet did not freeze spec/spec.md"
  jq -e --arg s "$(p_sha256 < "$spec")" 'any(.[]; .artifact == "spec/spec.md" and .sha256 == $s)' \
    "$ST/plans/$PRID/reviews/1/packet/manifest.json" >/dev/null || fail "plan review packet manifest omitted spec/spec.md"
}

# Bug it catches: plan spec accepted invalid, oversized, binary, symlinked, stale-rev, busy, or post-filing updates, or
# plan artifact replaced the spec of a busy plan or after its filing started.
t_planspecrefusal() {
  local rev good bad link big dir d rc
  pl_bare
  d=$ST/plans/$PFID
  rev=$(pl_rec "$PFID" .planRev)
  good=$T/$CASE/good.md
  bad=$T/$CASE/bad.md
  link=$T/$CASE/link.md
  big=$T/$CASE/big.md
  dir=$T/$CASE/dir
  printf '# Valid\n' > "$good"
  mkdir -p "$dir"
  ln -s "$good" "$link"

  # Missing, blank, NUL, invalid UTF-8, oversize file (with exact byte count), oversize stdin, symlink, directory.
  loop plan spec "$PFID" --rev "$rev" "$T/$CASE/missing.md" 2>/dev/null; [ $? = 2 ] || fail "missing file accepted"
  printf '   \n\t\n' > "$bad"
  loop plan spec "$PFID" --rev "$rev" "$bad" 2>/dev/null; [ $? = 2 ] || fail "blank file accepted"
  printf '# Hi\0Bye\n' > "$bad"
  loop plan spec "$PFID" --rev "$rev" "$bad" 2>/dev/null; [ $? = 2 ] || fail "NUL byte accepted"
  printf '\377\376# Bad\n' > "$bad"
  loop plan spec "$PFID" --rev "$rev" "$bad" 2>/dev/null; [ $? = 2 ] || fail "invalid UTF-8 accepted"
  python3 -c 'import sys; sys.stdout.buffer.write(b"a" * 300001)' > "$big"
  loop plan spec "$PFID" --rev "$rev" "$big" 2>"$T/$CASE/err"; rc=$?
  [ "$rc" = 2 ] && grep -q '300001 bytes' "$T/$CASE/err" || fail "oversize file not refused with exact count: rc=$rc err=$(cat "$T/$CASE/err")"
  loop plan spec "$PFID" --rev "$rev" - < "$big" 2>/dev/null; [ $? = 2 ] || fail "oversize stdin accepted"
  loop plan spec "$PFID" --rev "$rev" "$link" 2>/dev/null; [ $? = 2 ] || fail "symlink input accepted"
  loop plan spec "$PFID" --rev "$rev" "$dir" 2>/dev/null; [ $? = 2 ] || fail "directory input accepted"

  # Flag validation.
  loop plan spec "$PFID" --rev "$rev" --name 'a/b.md' "$good" 2>/dev/null; [ $? = 2 ] || fail "slash name accepted"
  loop plan spec "$PFID" --rev "$rev" --name '' "$good" 2>/dev/null; [ $? = 2 ] || fail "empty name accepted"
  loop plan spec "$PFID" --rev "$rev" --source-path $'a\nb' "$good" 2>/dev/null; [ $? = 2 ] || fail "multiline source-path accepted"
  loop plan spec "$PFID" --rev "$rev" --source-session '' "$good" 2>/dev/null; [ $? = 2 ] || fail "empty source-session accepted"
  loop plan spec "$PFID" --rev "$rev" --rev "$rev" "$good" 2>/dev/null; [ $? = 2 ] || fail "duplicate --rev accepted"
  loop plan spec "$PFID" --rev "$((rev + 1))" "$good" 2>/dev/null; [ $? = 2 ] || fail "stale --rev accepted"

  # Active run.
  jq -c --argjson pid "$$" --arg ps "$(p_started "$$")" '.state = "running" | .pid = $pid | .pstart = $ps' "$d/plan.json" > "$d/plan.json.tmp" && mv "$d/plan.json.tmp" "$d/plan.json"
  loop plan spec "$PFID" --rev "$rev" "$good" 2>/dev/null; [ $? = 2 ] || fail "active run accepted"
  loop plan artifact "$PFID" spec spec.md "$good" 2>/dev/null; [ $? = 2 ] || fail "plan artifact spec accepted during a run"
  jq -c '.state = "done" | .pid = null | .pstart = null' "$d/plan.json" > "$d/plan.json.tmp" && mv "$d/plan.json.tmp" "$d/plan.json"

  # Active review.
  mkdir -p "$d/reviews/1"
  jq -cn --argjson pid "$$" --arg ps "$(p_started "$$")" '{round:1,state:"running",pid:$pid,pstart:$ps}' > "$d/reviews/1/round.json"
  loop plan spec "$PFID" --rev "$rev" "$good" 2>/dev/null; [ $? = 2 ] || fail "active review accepted"
  loop plan artifact "$PFID" spec spec.md "$good" 2>/dev/null; [ $? = 2 ] || fail "plan artifact spec accepted during a review"
  rm -rf "$d/reviews"

  # Filing started (stopped and done must both refuse).
  mkdir -p "$d/filing"
  printf '{"state":"stopped","issues":[{"at":1,"state":"pending"}]}\n' > "$d/filing/journal.json"
  loop plan spec "$PFID" --rev "$rev" "$good" 2>/dev/null; [ $? = 2 ] || fail "unfinished filing accepted"
  printf '{"state":"done","issues":[{"at":1,"state":"filed","number":1}]}\n' > "$d/filing/journal.json"
  loop plan spec "$PFID" --rev "$rev" "$good" 2>/dev/null; [ $? = 2 ] || fail "completed filing accepted"
  loop plan artifact "$PFID" spec spec.md "$good" 2>/dev/null; [ $? = 2 ] || fail "plan artifact spec accepted after a filing"
  rm -rf "$d/filing"

  # Symlinked destination target.
  mkdir -p "$d/artifacts/spec"
  ln -s "$good" "$d/artifacts/spec/spec.md"
  loop plan spec "$PFID" --rev "$rev" "$good" 2>/dev/null; [ $? = 2 ] || fail "symlinked destination accepted"
  [ "$(pl_rec "$PFID" .planRev)" = "$rev" ] || fail "refused calls modified planRev"
}

# Bug it catches: plan read-spec followed symlinks, hung on non-regular files, returned missing/oversized specs, or returned wrong exit code.
t_planspecreadrefusal() {
  local d s target
  pl_bare
  d=$ST/plans/$PFID
  s=$d/artifacts/spec
  target=$T/$CASE/outside.md
  printf '# Secret\n' > "$target"

  # Missing spec.
  loop plan read-spec "$PFID" 2>/dev/null; [ $? = 2 ] || fail "missing spec did not exit 2"

  # Symlinked spec file.
  mkdir -p "$s"
  ln -s "$target" "$s/spec.md"
  loop plan read-spec "$PFID" 2>"$T/$CASE/err"; [ $? = 2 ] && grep -qi 'symlink' "$T/$CASE/err" \
    || fail "symlinked spec not refused: $(cat "$T/$CASE/err")"
  rm -f "$s/spec.md"

  # Directory at spec.md (non-regular).
  mkdir "$s/spec.md"
  loop plan read-spec "$PFID" 2>/dev/null; [ $? = 2 ] || fail "directory spec not refused"
  rmdir "$s/spec.md"

  # FIFO at spec.md (must fail promptly without blocking).
  mkfifo "$s/spec.md"
  CONVEYOR_MAIN=$R CONVEYOR_CARDS=$T/$CASE/cards timeout "$(loadlimit 10)" bash "$SRC/conveyor.sh" plan read-spec "$PFID" 2>/dev/null
  [ $? = 2 ] || fail "FIFO spec not refused cleanly"
  rm -f "$s/spec.md"

  # Oversized spec.md.
  python3 -c 'import sys; sys.stdout.buffer.write(b"x" * 300001)' > "$s/spec.md"
  loop plan read-spec "$PFID" 2>"$T/$CASE/err"; [ $? = 2 ] && grep -q '300001 bytes' "$T/$CASE/err" \
    || fail "oversized spec not refused: $(cat "$T/$CASE/err")"
  rm -rf "$s"

  # Symlinked spec directory.
  ln -s "$T/$CASE" "$s"
  loop plan read-spec "$PFID" 2>/dev/null; [ $? = 2 ] || fail "symlinked spec directory not refused"
}

# Bug it catches: plan artifact rejected spec kind, skipped symlink/content validation for spec artifacts, or replaced
# spec.md and left the name and source of the spec before it in the record.
t_planspecartifact() {
  local f link rev
  pf_setup
  pf_round '[]'
  f=$T/$CASE/custom.md
  link=$T/$CASE/link.md
  printf '# Custom\n' > "$f"
  ln -s "$f" "$link"
  rev=$(pl_rec "$PFID" .planRev)
  loop plan artifact "$PFID" spec custom.md "$f" >/dev/null || fail "plan artifact spec failed"
  [ "$(pl_rec "$PFID" .planRev)" = "$((rev + 1))" ] || fail "plan artifact spec did not bump planRev"
  [ "$(jq -r .stale "$ST/plans/$PFID/reviews/1/round.json")" = true ] || fail "plan artifact spec did not mark review stale"
  printf '# Custom stdin\n' | loop plan artifact "$PFID" spec custom.md - >/dev/null || fail "plan artifact spec stdin failed"
  [ "$(<"$ST/plans/$PFID/artifacts/spec/custom.md")" = '# Custom stdin' ] || fail "plan artifact spec stdin lost bytes"
  loop plan artifact "$PFID" spec custom.md "$link" 2>/dev/null; [ $? = 2 ] || fail "plan artifact spec accepted symlink"
  loop plan spec "$PFID" --name first.md --source-path docs/first.md --source-session s1 - <<<'# First' > /dev/null || fail "plan spec failed"
  loop plan artifact "$PFID" spec spec.md "$f" > /dev/null || fail "plan artifact spec spec.md failed"
  ps_read_ok | jq -e '.name == "custom.md" and .sourcePath == null and .sourceSessionId == null and .markdown == "# Custom\n"' > /dev/null \
    || fail "plan artifact kept the metadata of the spec before it: $(pl_rec "$PFID" .spec)"
  printf '# Nul\0Byte\n' > "$f"
  loop plan artifact "$PFID" spec custom.md "$f" 2>/dev/null; [ $? = 2 ] || fail "plan artifact spec accepted NUL byte"
}

# Bug it catches: plan seed spent, ran a model, lost an option, a screenshot's final path or an exact byte, or started at
# another revision; plan list gave the Markdown, no spec key on a plan with none, a title from a line in a code or HTML
# block, the spec's title on a plan with its own, or the metadata of a spec that a stopped replacement never put in place.
t_planseed() {
  local d id bare spec=$T/$CASE/feature.md
  pl_setup_nohost
  printf '\n```sh\n# not a title\n```\n\n<pre>\n# Example\n</pre>\n\n# Seeded title #\n\nBODYMARK, no last newline' > "$spec"
  printf '<html><body>Page</body></html>' > "$T/$CASE/page.html"
  printf '\211PNG\r\n\032\n' > "$T/$CASE/screen"
  id=$(loop plan seed --title ' My plan ' --name seed.md --source-path docs/feature.md --source-session s1 --cli claude --model claude-sonnet-5-5 --effort high \
    --usd 7.5 --mockup "$T/$CASE/page.html" --shot one "$T/$CASE/screen" --shot two "$T/$CASE/screen" "$spec" 2> "$T/$CASE/err") || fail "plan seed failed: $(cat "$T/$CASE/err")"
  [[ $id =~ ^[0-9a-f]{12}$ ]] || fail "plan seed did not print just an id: $id"
  d=$ST/plans/$id
  cmp -s "$spec" "$d/artifacts/spec/spec.md" && cmp -s "$T/$CASE/page.html" "$d/artifacts/mockup/v1" || fail "the spec or the mockup is not stored as given"
  jq -e --arg id "$id" --arg sha "$(p_sha256 < "$spec")" --argjson n "$(wc -c < "$spec")" --arg dir "$d/attachments/" '
    .id == $id and .state == "seeded" and .planRev == 1 and .run == 0 and .ground == "pending" and .name == "My plan" and .planusd == 7.5
    and [.cli, .model, .effort] == ["claude", "claude-sonnet-5-5", "high"] and (has("batchStale") or has("specWas") | not)
    and (.spec | .name == "seed.md" and .sha256 == $sha and .bytes == $n and .sourcePath == "docs/feature.md" and .sourceSessionId == "s1")
    and (.shots | map(.name)) == ["one", "two"] and all(.shots[]; .path | startswith($dir))' "$d/plan.json" > /dev/null || fail "the seeded record is wrong: $(cat "$d/plan.json")"
  cmp -s "$T/$CASE/screen" "$(pl_rec "$id" '.shots[1].path')" || fail "the second screenshot is not at its path"

  bare=$(loop plan seed - < "$spec") || fail "plan seed from stdin with no option failed"
  jq -e '.planusd == 20 and .spec.name == "spec.md" and (has("name") or has("cli") or has("shots") | not)' "$ST/plans/$bare/plan.json" > /dev/null || fail "the plan with no option is wrong: $(cat "$ST/plans/$bare/plan.json")"
  [ ! -s "$STUB/pl-args" ] && [ ! -s "$ST/plans/spend.jsonl" ] && [ ! -e "$d/runs" ] && [ ! -e "$d/messages.jsonl" ] || fail "plan seed started a run or wrote a cost"

  # The replacement ends right after the record write, so spec.md still has the first bytes. plan list ends no replacement.
  # shellcheck disable=SC2016 # expanded in fx_in
  fx_in '. "$HERE/lib/planrun.sh" && . "$HERE/lib/planreview.sh" || exit 1
    prvstale() { exit 7; }
    plancmd spec '"$id"' --name other.md - <<< "# Other"'
  [ "$RC" = 7 ] && [ "$(pl_rec "$id" .spec.name)" = other.md ] || fail "the replacement did not stop after the record write: exit $RC"
  loop plan list > "$T/$CASE/list" || fail "plan list failed"
  jq -e --arg id "$id" --arg bare "$bare" 'INDEX(.id) | (.[$id] | .title == null and .name == "My plan" and .spec.name == "seed.md" and .state == "seeded" and .spent == 0
      and (.mockups | map(.name)) == ["v1"] and (has("specWas") | not))
    and (.[$bare] | .title == "Seeded title" and (.spec | keys) == ["bytes", "name", "sha256", "sourcePath", "sourceSessionId", "updatedAt"] and .spec.sourcePath == null)' \
    "$T/$CASE/list" > /dev/null || fail "plan list is wrong for the seeded plans: $(cat "$T/$CASE/list")"
  ! grep -qF BODYMARK "$T/$CASE/list" || fail "plan list gives the spec's text"
  rm -rf "$d/artifacts/spec" && jq -c 'del(.spec, .specWas)' "$d/plan.json" > "$T/$CASE/rec" && cp "$T/$CASE/rec" "$d/plan.json" || fail "the spec could not be removed"
  loop plan list | jq -e --arg id "$id" '.[] | select(.id == $id) | has("spec") and .spec == null and .title == null' > /dev/null || fail "a plan with no spec has no null spec"
}

# Bugs it catches: a line in the text of a script ended the script's block, so plan list gave the `# Example` after it as
# the title: `</pre>`, `</script` with a nonbreaking space before its `>` (nbsp), or `</script>` spelled with the long s
# U+017F (longs); or `</script >` did not end the block, so the heading after it was lost and the title was null (space).
t_planspectitle() {
  local x
  pl_setup_nohost
  for x in 'pre.md </pre>' $'nbsp.md </script\302\240>' $'longs.md </\305\277cript>'; do
    # shellcheck disable=SC2016 # the backticks are the script's own
    printf '%s\n' '<script>' 'const sample = `' "${x#* }" '# Example' '`;' '</script>' '' '# Real title' | loop plan seed --name "${x%% *}" - > /dev/null \
      || fail "plan seed ${x%% *} failed"
  done
  printf '%s\n' '<script>' '</script >' '<pre>Example</pre>' '' '# Real title' | loop plan seed --name space.md - > /dev/null || fail "plan seed space.md failed"
  loop plan list > "$T/$CASE/list" || fail "plan list failed"
  jq -e 'length == 4 and all(.[]; .title == "Real title")' "$T/$CASE/list" > /dev/null \
    || fail "a title is not the first heading outside the script: $(jq -c 'map([.spec.name, .title])' "$T/$CASE/list")"
}

# Bug it catches: plan seed took a bad spec, option, mockup or screenshot, left a folder of the refused plan, gave no exact
# size for a spec on stdin, or refused a spec of exactly 300,000 bytes.
t_planseedrefusal() {
  local w=$T/$CASE/w out rc c nine=()
  setup '[]'
  mkdir -p "$w" && printf '# Good\n' > "$w/good" && printf ' \n\t' > "$w/blank" && printf '# a\0b' > "$w/nul" && printf '\377\376' > "$w/latin" && ln -s good "$w/link" \
    && python3 -c 'import sys; sys.stdout.write("a" * 300000)' > "$w/max" && { cat "$w/max"; printf '%070000d' 0; } > "$w/big" && : > "$w/empty" && printf 'text' > "$w/nopage" \
    && printf '<p>' > "$w/page" && ln -s page "$w/pagelink" && python3 -c 'print("<" * 5242880)' > "$w/bigpage" || fail "the inputs could not be made"
  sd_refused() { # <text the refusal holds> <plan seed argument>...
    out=$(loop plan seed "${@:2}" 2>&1 < "$w/big"); rc=$?
    [ "$rc" = 2 ] && [[ $out == *"$1"* ]] || fail "plan seed ${*:2} was not refused with \"$1\" (exit $rc): $out"
    out=$(find "$ST/plans" -mindepth 1 ! -name index.lock 2> /dev/null)
    [ -z "$out" ] || fail "the refused plan seed ${*:2} left files: $out"
  }
  sd_refused '370000 bytes' "$w/big"
  sd_refused '370000 bytes' -
  for c in blank:empty empty:empty nul:NUL latin:UTF-8 link:symlink gone:'cannot be read'; do sd_refused "${c#*:}" "$w/${c%%:*}"; done
  sd_refused 'at its end'
  sd_refused 'one --title' --title a --title b "$w/good"
  sd_refused '1 to 80 characters' --title $'a\nb' "$w/good"
  sd_refused '1 to 80 characters' --title "$(printf 'x%.0s' {1..81})" "$w/good"
  sd_refused 'above 0' --usd 0 "$w/good"
  sd_refused 'no model name' --cli claude "$w/good"
  sd_refused 'not a link' --mockup "$w/pagelink" "$w/good"
  sd_refused 'not an HTML document' --mockup "$w/nopage" "$w/good"
  sd_refused 'larger than 5242880 bytes' --mockup "$w/bigpage" "$w/good"
  sd_refused 'PNG, JPEG or WebP' --mockup "$w/page" --shot a "$w/page" "$w/good"
  sd_refused 'a name and a file' --shot a "$w/good"
  printf '\211PNG\r\n\032\n' > "$w/screen"
  for c in {1..9}; do nine+=(--shot "$c" "$w/screen"); done
  sd_refused 'before adding a ninth' "${nine[@]}" "$w/good"
  loop plan seed "$w/max" > /dev/null || fail "a spec of 300,000 bytes was refused"
}

# Bug it catches: a seeded plan could not take its first message, its first turn was no start, a plan with no seat ran on
# "null" or gave no way on, the prompt had no spec or put it after the talk, or a turn ran without a spec changed by hand.
t_planseedstep() {
  local id d out rc
  pl_setup_nohost
  id=$(printf '# Spec\n\nKeep one\n\n\nlast line' | loop plan seed --name a.md -) || fail "plan seed failed"
  d=$ST/plans/$id
  out=$(loop plan step "$id" "$STUB/pl-msg" 2>&1); rc=$?
  [ "$rc" = 2 ] && [[ $out == *'--cli, --model and --effort'* ]] && [ ! -e "$d/messages.jsonl" ] || fail "a step with no seat was not refused with the way on, or left its message (exit $rc): $out"
  out=$(loop plan resume "$id" --cli claude --model claude-sonnet-5-5 --effort high 2>&1); rc=$?
  [ "$rc" = 2 ] && [[ $out == *'has no turn yet'* ]] || fail "a resume with no turn was not refused (exit $rc): $out"
  loop plan step "$id" --cli claude --model claude-sonnet-5-5 --effort high --rev 1 "$STUB/pl-msg" || fail "the first step was refused"
  pl_wait "$id" 'done' # The real runner gives the planner its prompt.
  jq -e '.run == 1 and .kind == "start" and .cli == "claude"' "$d/plan.json" > /dev/null || fail "the first turn is not a start: $(cat "$d/plan.json")"
  # shellcheck disable=SC2016 # expanded in fx_in
  fx_in '. "$HERE/lib/planrun.sh" && . "$HERE/lib/planreview.sh" && printf "%s\n\n## Author-provided spec (a.md)\n\nThe owner wrote this spec." "$PLANASK"'
  [ "$RC" = 0 ] && [[ $(<"$STUB/pl-prompt") == "$(<"$T/$CASE/run.out")"*'Give decision blocks only for the open questions'*$'\n\n# Spec\n\nKeep one\n\n\nlast line\n\n## The owner\n\nwhat next?'* ]] \
    || fail "the prompt does not have the spec right after PLANASK, before the talk: $(head -c 9000 "$STUB/pl-prompt" | tail -n 30)"

  echo '# By hand' > "$d/artifacts/spec/spec.md"
  out=$(loop plan step "$id" "$STUB/pl-msg" 2>&1) && fail "a step ran with a spec changed by hand"
  [[ $out == *"Run plan spec $id"* ]] && [ "$(wc -l < "$STUB/pl-args")" = 1 ] || fail "the refusal does not name plan spec, or a planner ran: $out"
}

# Bug it catches: a seeded plan with every choice in its spec could not be drafted, or its draft was no start turn; or a
# decision with no choice, one not of the form (alone or beside a chosen one), or an empty spec let a draft run;
# or the refusal did not name the decision not of the form.
t_planseeddraft() {
  local id d c out rc
  pl_setup_nohost; pf_bodies
  id=$(printf '# Spec\n' | loop plan seed --cli claude --model claude-sonnet-5-5 --effort high -) || fail "plan seed failed"
  d=$ST/plans/$id
  pl_draft "$(jq -cn --arg a "$PFB2" '[{title: "Plan batch store", body: $a}]')"
  loop plan draft "$id" || fail "a draft of a seeded plan with no decision was refused"
  pl_wait "$id" 'done' # The real runner saves the draft.
  jq -e '.run == 1 and .kind == "start" and .draftRun == 1' "$d/plan.json" > /dev/null || fail "the first draft is not a start turn: $(cat "$d/plan.json")"
  loop plan list | jq -e '.[0] | .batchFresh == true and .saved.decision == true and .title == "Plan"' > /dev/null || fail "the draft is not saved, or the title is not the saved plan's: $(loop plan list)"

  sd_nodraft() { # <what lets no draft run>
    out=$(loop plan draft "$id" 2>&1); rc=$?
    [ "$rc" = 2 ] && [[ $out == *'each decision needs a choice first'* ]] && [ "$(pl_rec "$id" .run)" = 1 ] || fail "$1 let a draft run (exit $rc): $out"
  }
  for c in 'not JSON' '{"id":"D-01","title":"Store","options":[{"id":"A","name":"Files"},{"id":"B","name":"SQLite"}]}'; do
    echo "$c" > "$d/artifacts/decision/D-01"; sd_nodraft "the decision $c"
  done
  loop plan pick "$id" D-01 A > /dev/null || fail "plan pick D-01 A failed"
  loop plan artifact "$id" decision D-02 - <<< 'not JSON' > /dev/null || fail "plan artifact D-02 failed"
  sd_nodraft 'a chosen decision beside one that is not JSON'
  [[ $out == *D-02* && $out != *D-01* ]] || fail "the refusal does not name D-02 alone as the decision to save again: $out"
  rm "$d/artifacts/decision/D-01" "$d/artifacts/decision/D-02"; : > "$d/artifacts/spec/spec.md"; sd_nodraft 'an empty spec'
}
