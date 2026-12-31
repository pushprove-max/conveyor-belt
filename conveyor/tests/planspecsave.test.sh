#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 240
# Engine cases: a save of a plan's spec that failed or stopped part way, and what the next commands make of it
# (`conveyor.sh plan spec | read-spec | list`). The other spec cases are in planspec.test.sh.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/planfile.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/plan.sh"

# <bash> <plan arguments>: a plan command in the loaded engine, after that bash (a stand-in for one of its functions).
pss_in() {
  # shellcheck disable=SC2016 # expanded in fx_in
  fx_in '. "$HERE/lib/planrun.sh" && . "$HERE/lib/planreview.sh" || exit 1
    '"$1"'
    plancmd '"$2"
}

# <spec file>: a save of it that ends right after the record write, with the replacement still pending in the record.
pss_stop() {
  pss_in 'prvstale() { exit 7; }' "spec $PFID $1"
  [ "$RC" = 7 ] && jq -e --arg n "${1##*/}" 'has("specWas") and .spec.name == $n' "$ST/plans/$PFID/plan.json" > /dev/null \
    || fail "the save did not stop with its replacement pending: exit $RC, $(cat "$ST/plans/$PFID/plan.json")"
}

# <failed | stopped>: replace old.md by new.md with a save that ends that way, then, with no other command between, read
# plan list and give the same command again.
pss_retry() {
  local d rev old new rc
  pf_setup
  d=$ST/plans/$PFID old=$T/$CASE/old.md new=$T/$CASE/new.md
  printf '# Old\n' > "$old"
  printf '# New\n' > "$new"
  loop plan spec "$PFID" "$old" > /dev/null || fail "attach failed"
  pf_round '[]'
  if [ "$1" = failed ]; then
    chmod 500 "$d/reviews/1"
    loop plan spec "$PFID" "$new" > "$T/$CASE/out" 2>&1; rc=$?
    chmod 700 "$d/reviews/1"
    [ "$rc" = 1 ] || fail "a read-only review folder gave exit $rc: $(cat "$T/$CASE/out")"
  else pss_stop "$new"; fi
  cmp -s "$old" "$d/artifacts/spec/spec.md" || fail "the $1 save published the new spec"
  loop plan list | jq -e --arg s "$(p_sha256 < "$old")" '.[0].spec | .name == "old.md" and .sha256 == $s' > /dev/null \
    || fail "after the $1 save, plan list gives a spec that was not stored: $(cat "$d/plan.json")"
  rev=$(pl_rec "$PFID" .planRev)
  [ "$(loop plan spec "$PFID" --rev "$rev" "$new")" = "Spec updated · rev $((rev + 1))" ] || fail "the same command after the $1 save did not finish it"
  cmp -s "$new" "$d/artifacts/spec/spec.md" && loop plan list | jq -e '.[0] | .spec.name == "new.md" and .round.stale == true' > /dev/null \
    || fail "the same command after the $1 save left the old spec or a fresh review: $(cat "$d/plan.json")"
}

# Would catch: a failed save that keeps the new spec's metadata, so plan list shows a spec that was not stored.
t_planspecretryfailed() { pss_retry failed; }

# Would catch: with the new spec's hash still in the record, plan list showing that spec, or the same command again taking
# the hash for a finished save and printing "Spec unchanged".
t_planspecretrystopped() { pss_retry stopped; }

# Bug it catches: with a replacement pending, a spec.md outside the plan, behind a linked folder or file, settled the record
# before read-spec refused the link, and chose the metadata that plan list shows. The last part makes the folder a link as
# the reader starts, after any check in the shell.
t_planspecsettlelink() {
  local d p was rc full=artifacts/spec/spec.md out=$T/$CASE/outside
  pl_bare
  d=$ST/plans/$PFID
  printf '# Old\n' | loop plan spec "$PFID" --name old.md - > /dev/null || fail "attach failed"
  printf '# New\n' > "$T/$CASE/new.md"
  pss_stop "$T/$CASE/new.md"
  was=$(cat "$d/plan.json")
  for p in artifacts artifacts/spec "$full"; do
    # The file outside has the new bytes: a reader that follows the link takes the replacement for a finished one.
    cp -R "$d/$p" "$out" && cp "$T/$CASE/new.md" "$out${full#"$p"}" && mv "$d/$p" "$T/$CASE/real" && ln -s "$out" "$d/$p" || fail "the link at $p could not be made"
    loop plan list 2> "$T/$CASE/err" | jq -e '.[0].spec.name == "old.md"' > /dev/null && grep -qF symlink "$T/$CASE/err" \
      || fail "plan list followed the link at $p or did not name it: $(cat "$T/$CASE/err")"
    loop plan read-spec "$PFID" > /dev/null 2> "$T/$CASE/err"; rc=$?
    [ "$(cat "$d/plan.json")" = "$was" ] || fail "a link at $p settled the record: $(cat "$d/plan.json")"
    [ "$rc" = 2 ] && grep -qF 'is not finished' "$T/$CASE/err" && grep -qF symlink "$T/$CASE/err" || fail "a link at $p gave exit $rc: $(cat "$T/$CASE/err")"
    rm "$d/$p" && mv "$T/$CASE/real" "$d/$p" && rm -r "$out" || fail "$p could not be put back"
  done

  mkdir "$out" && cp "$T/$CASE/new.md" "$out/spec.md" || fail "the folder outside could not be made"
  pss_in "python3() { [ -L '$d/artifacts/spec' ] || { mv '$d/artifacts/spec' '$T/$CASE/real' && ln -s '$out' '$d/artifacts/spec'; }; command python3 \"\$@\"; }" "read-spec $PFID"
  [ -L "$d/artifacts/spec" ] && [ "$(cat "$d/plan.json")" = "$was" ] || fail "a folder swapped for a link settled the record: $(cat "$d/plan.json")"
  [ "$RC" = 2 ] && grep -qF symlink "$T/$CASE/run.out" || fail "a folder swapped for a link gave exit $RC: $(cat "$T/$CASE/run.out")"
  rm "$d/artifacts/spec" && mv "$T/$CASE/real" "$d/artifacts/spec" || fail "the folder could not be put back"
  loop plan read-spec "$PFID" 2> "$T/$CASE/err" | jq -e '.name == "old.md"' > /dev/null || fail "the spec put back is not readable: $(cat "$T/$CASE/err")"
}

# Holds what docs/commands.md says of plan read-spec when the new text was put into spec.md by hand before a save that
# failed. Would catch: read-spec giving that text while the review cannot be marked stale, or with the earlier metadata.
t_planspechandread() {
  local d old rc rd
  pf_setup
  d=$ST/plans/$PFID old=$T/$CASE/old.md
  printf '# Old\n' > "$old"
  loop plan spec "$PFID" "$old" > /dev/null && printf '# New\n' | loop plan spec "$PFID" --name new.md - > /dev/null || fail "attach and replace failed"
  pf_round '[]'
  cp "$old" "$d/artifacts/spec/spec.md"
  chmod 500 "$d/reviews/1"
  loop plan spec "$PFID" --name again.md "$old" > "$T/$CASE/out" 2>&1; rc=$?
  loop plan read-spec "$PFID" > "$T/$CASE/read" 2> "$T/$CASE/err"; rd=$?
  chmod 700 "$d/reviews/1"
  [ "$rc" = 1 ] && [ "$rd" = 1 ] && [ ! -s "$T/$CASE/read" ] || fail "with a read-only review folder: save exit $rc, read exit $rd, $(cat "$T/$CASE/out" "$T/$CASE/read")"
  loop plan read-spec "$PFID" 2> "$T/$CASE/err" | jq -e '.name == "again.md" and .markdown == "# Old\n"' > /dev/null || fail "read-spec did not give the new spec: $(cat "$T/$CASE/err")"
  [ "$(jq -r .stale "$d/reviews/1/round.json")" = true ] || fail "read-spec left the review fresh"
}
