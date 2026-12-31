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

# Bug it catches: with a replacement pending, plan list hashed the reviewed spec.md of a folder outside the plan, behind a
# linked spec or artifacts folder, and gave saved.review true for a spec that its reader refuses.
t_planspeclistlink() {
  local d p out=$T/$CASE/outside
  pf_setup
  d=$ST/plans/$PFID
  printf '# Old\n' | loop plan spec "$PFID" --name old.md - > /dev/null || fail "attach failed"
  pf_round '[]'
  printf '# New\n' > "$T/$CASE/new.md"
  pss_stop "$T/$CASE/new.md"
  loop plan list | jq -e '.[0].saved.review == true' > /dev/null || fail "the review of the stored spec is not valid before the link"
  for p in artifacts/spec artifacts; do
    mv "$d/$p" "$out" && ln -s "$out" "$d/$p" || fail "the link at $p could not be made"
    loop plan list 2> "$T/$CASE/err" | jq -e '.[0].saved.review == false' > /dev/null || fail "plan list took the review from behind the link at $p: $(cat "$T/$CASE/err")"
    grep -q 'the \(specs\|artifacts\) .*symlink' "$T/$CASE/err" || fail "plan list did not name the link at $p: $(cat "$T/$CASE/err")"
    rm "$d/$p" && mv "$out" "$d/$p" || fail "$p could not be put back"
  done
}

# Bug it catches: a file that cannot be read, behind a linked artifacts folder, ended plan list with no plan listed and no
# word of the link.
t_planspeclistmode() {
  local d out=$T/$CASE/outside
  pf_setup
  d=$ST/plans/$PFID
  printf '# Old\n' | loop plan spec "$PFID" - > /dev/null || fail "attach failed"
  pf_round '[]'
  mv "$d/artifacts" "$out" && ln -s "$out" "$d/artifacts" && chmod 000 "$out/decision/plan" || fail "the link could not be made"
  loop plan list 2> "$T/$CASE/err" | jq -e 'length == 1 and (.[0] | .mockups == [] and .decisionNames == [] and .batch == null and .batchFresh == false and .saved.decision == false and .saved.review == false)' >/dev/null \
    || fail "plan list failed or read behind the link: $(cat "$T/$CASE/err")"
  grep -qF "$d/artifacts is a symlink" "$T/$CASE/err" || fail "plan list did not name the link: $(cat "$T/$CASE/err")"
}

# Bug it catches: the link check of the spec also hid the decisions, mockups and batch behind a linked decision or mockup
# folder, so a batch whose mockup is there was "refused".
t_planspeclistfolders() {
  local d p before after out=$T/$CASE/outside
  pf_setup
  d=$ST/plans/$PFID
  printf '# Spec\n' | loop plan spec "$PFID" - > /dev/null || fail "attach failed"
  pf_round '[]'
  before=$(loop plan list) && jq -e '.[0] | (.batch | type == "array") and .saved.review == true' <<<"$before" > /dev/null || fail "the plan has no batch and review before the link: $before"
  for p in decision mockup; do
    mv "$d/artifacts/$p" "$out" && ln -s "$out" "$d/artifacts/$p" || fail "the link at $p could not be made"
    after=$(loop plan list) && [ "$after" = "$before" ] || fail "the link at $p changed plan list: $after"
    rm "$d/artifacts/$p" && mv "$out" "$d/artifacts/$p" || fail "$p could not be put back"
  done
}

# Bug it catches: with artifacts/mockup linked to a folder with a mockup, plan list gave batchFresh true for a draft made
# from no mockup, which plan review refuses as its inputs changed.
t_planspeclistdraft() {
  local d
  pf_setup_plain
  d=$ST/plans/$PFID
  mv "$d/artifacts/mockup" "$T/$CASE/other" && mkdir "$d/artifacts/mockup" || fail "the mockup could not be moved out"
  pf_recorddraft
  loop plan list | jq -e '.[0].batchFresh == true' > /dev/null || fail "the draft is not fresh before the link"
  rmdir "$d/artifacts/mockup" && ln -s "$T/$CASE/other" "$d/artifacts/mockup" || fail "the link could not be made"
  loop plan list | jq -e '.[0] | (.batch | type == "array") and .batchFresh == false' > /dev/null || fail "plan list hid the draft or gave it as fresh"
  ! loop plan review "$PFID" --seat claude,claude-sonnet-5-5,high,arch > "$T/$CASE/out" 2>&1 && grep -q 'the plan has no draft of its issues for the decisions, mockups and spec as they are' "$T/$CASE/out" \
    || fail "plan review did not refuse the draft as plan list shows it: $(cat "$T/$CASE/out")"
}

# Bug it catches: with a relative stateDir in the host file, plan list refused a good spec and gave saved.review false, and
# read-spec refused it too.
t_planspecrelative() {
  pf_setup
  printf '# Old\n' | loop plan spec "$PFID" - > /dev/null || fail "attach failed"
  pf_round '[]'
  mkdir -p "$T/$CASE/config/conveyor" && echo '{"stateDir":"conveyor/state"}' > "$T/$CASE/config/conveyor/host.json" || fail "the host file could not be written"
  (cd "$R" && XDG_CONFIG_HOME=$T/$CASE/config CONVEYOR_MAIN=$R bash "$SRC/conveyor.sh" plan list) 2> "$T/$CASE/err" | jq -e '.[0].saved.review == true' > /dev/null \
    || fail "plan list lost the review with a relative stateDir: $(cat "$T/$CASE/err")"
  (cd "$R" && XDG_CONFIG_HOME=$T/$CASE/config CONVEYOR_MAIN=$R bash "$SRC/conveyor.sh" plan read-spec "$PFID") 2> "$T/$CASE/err" | jq -e '.markdown == "# Old\n"' > /dev/null \
    || fail "read-spec refused the spec with a relative stateDir: $(cat "$T/$CASE/err")"
}

# Bug it catches: plan list gave no word of a linked artifacts folder when the folder behind the link has no spec.
t_planspeclistempty() {
  local d
  pl_bare
  d=$ST/plans/$PFID
  printf '# Old\n' | loop plan spec "$PFID" - > /dev/null || fail "attach failed"
  mv "$d/artifacts" "$T/$CASE/real" && mkdir "$T/$CASE/empty" && ln -s "$T/$CASE/empty" "$d/artifacts" || fail "the link could not be made"
  loop plan list 2> "$T/$CASE/err" | jq -e 'length == 1' > /dev/null || fail "plan list did not list the plan: $(cat "$T/$CASE/err")"
  grep -q 'the artifacts of .*symlink' "$T/$CASE/err" || fail "plan list did not name the link: $(cat "$T/$CASE/err")"
}

# <plan folder> <spec text>: that spec attached to the plan of pl_bare, which then has no name of its own.
pss_unnamed() {
  printf '%s\n' "$2" | loop plan spec "$PFID" - > /dev/null || fail "attach failed"
  jq '.name = null' "$1/plan.json" > "$T/$CASE/plan.json" && cp "$T/$CASE/plan.json" "$1/plan.json" || fail "the plan's name could not be removed"
}

# Bug it catches: the title in plan list came from an own read of spec.md with no size limit, which took all of a big file.
t_planspectitlebig() {
  local d title
  pl_bare
  d=$ST/plans/$PFID
  pss_unnamed "$d" '# Small'
  { printf '# Too big\n'; head -c 300000 /dev/zero | tr '\0' x; } > "$d/artifacts/spec/spec.md" || fail "the big spec could not be made"
  title=$(loop plan list 2> "$T/$CASE/err" | jq -r '.[0].title')
  [ "$title" = null ] || fail "plan list read the title '$title' from a spec over the limit"
  grep -qF 'over the 300000 byte limit' "$T/$CASE/err" || fail "plan list did not name the limit: $(cat "$T/$CASE/err")"
}

# Bug it catches: a spec folder swapped for a link after the check for links, before the read, gave plan list a title from
# outside the plan. The other writer acts as plantitle() asks for the plan's name, which is between the two.
t_planspectitleswap() {
  local d title out=$T/$CASE/outside
  pl_bare
  d=$ST/plans/$PFID
  pss_unnamed "$d" '# Inside'
  mkdir "$out" && printf '# Outside\n' > "$out/spec.md" || fail "the folder outside could not be made"
  pss_in "jq() { case \"\$*\" in *'.name == null'*) mv '$d/artifacts/spec' '$T/$CASE/real' && ln -s '$out' '$d/artifacts/spec' ;; esac; command jq \"\$@\"; }" list
  [ -L "$d/artifacts/spec" ] || fail "the folder was not swapped: $(cat "$T/$CASE/run.out")"
  title=$(sed -n '/^\[/p' "$T/$CASE/run.out" | jq -r '.[0].title')
  [ "$RC" = 0 ] && [ "$title" = null ] || fail "plan list gave exit $RC and the title '$title': $(cat "$T/$CASE/run.out")"
  grep -q 'for its title: .*symlink' "$T/$CASE/run.out" || fail "plan list did not name the link: $(cat "$T/$CASE/run.out")"
}

# Bug it catches: plan list took the title of a plan from the spec.md of a folder outside it, behind a linked artifacts folder.
t_planspectitlelink() {
  local d title
  pl_bare
  d=$ST/plans/$PFID
  pss_unnamed "$d" '# From the spec'
  title=$(loop plan list | jq -r '.[0].title')
  [ "$title" = 'From the spec' ] || fail "the title is not that of the spec before the link: $title"
  mv "$d/artifacts" "$T/$CASE/outside" && ln -s "$T/$CASE/outside" "$d/artifacts" || fail "the link could not be made"
  title=$(loop plan list 2> "$T/$CASE/err" | jq -r '.[0].title')
  [ "$title" = null ] || fail "plan list gave the title '$title' from behind the link: $(cat "$T/$CASE/err")"
}

# Bug it catches: with a replacement pending, recovery read all of spec.md into memory, so a file larger than the memory
# ended read-spec before it could say that the spec is over the limit. The file is sparse, and the most memory that each
# python took is measured, as macOS has no limit to set on it.
t_planspecsettlebig() {
  local d peak
  pl_bare
  d=$ST/plans/$PFID
  printf '# Old\n' | loop plan spec "$PFID" --name old.md - > /dev/null || fail "attach failed"
  printf '# New\n' > "$T/$CASE/new.md"
  pss_stop "$T/$CASE/new.md"
  dd if=/dev/null of="$d/artifacts/spec/spec.md" bs=1 seek=268435456 2> /dev/null || fail "the big spec could not be made"
  # ru_maxrss is in bytes on macOS and in KiB on Linux.
  cat > "$T/$CASE/peak.py" <<'PY' || fail "the memory meter could not be written"
import resource, subprocess, sys
rc = subprocess.call([sys.executable, *sys.argv[2:]])
peak = resource.getrusage(resource.RUSAGE_CHILDREN).ru_maxrss * (1 if sys.platform == "darwin" else 1024)
with open(sys.argv[1], "a") as f:
    print(peak, file=f)
sys.exit(rc)
PY
  pss_in "python3() { command python3 '$T/$CASE/peak.py' '$T/$CASE/peak' \"\$@\"; }" "read-spec $PFID"
  [ "$RC" = 2 ] && grep -qF 'is 268435456 bytes, over the 300000 byte limit' "$T/$CASE/run.out" \
    || fail "read-spec of a big spec gave exit $RC: $(tail -n 3 "$T/$CASE/run.out")"
  peak=$(sort -n "$T/$CASE/peak" | tail -n 1)
  [ "$peak" -gt 0 ] && [ "$peak" -lt 134217728 ] || fail "a python of read-spec took $peak bytes of memory for a spec of 268435456 bytes"
  jq -e '.spec.name == "old.md" and (has("specWas") | not)' "$d/plan.json" > /dev/null || fail "recovery did not end: $(cat "$d/plan.json")"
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
