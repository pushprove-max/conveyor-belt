#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 240
# Engine cases: a plan's filing that goes on after a stop (`conveyor.sh planissues --filed`, commands/parts.sh): the
# frozen issues, filed or not, are not checked again by a newer Data rule, and a refusal of them before a create marks
# none ambiguous; and the check of each issue's size before planissues runs.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
# The case helpers: pf_setup, pf_batch, pf_plain, pf_round, pf_nowrite and pf_journal.
. "$(dirname "${BASH_SOURCE[0]}")/helpers/planfile.sh"

# A second tab's answer for @2 must not settle @3 after another tab continues the same revision.
t_planfileanswer() {
  local rec rev sha j out=$T/$CASE/out next
  pf_setup
  j=$ST/plans/$PFID/filing/journal.json
  # stub: GitHub gives no reply for each child on its first create.
  echo 'if [ "$n" != 100101 ] && [ ! -e "$STUB/$n" ]; then touch "$STUB/$n"; exit 124; fi' > "$STUB/create-cmd"
  ! loop plan file "$PFID" > "$out" 2>&1 || fail "no stop at @2"
  rec=$(loop plan list | jq -ce '.[0] | select(.filing.repo == "https://github.com/o/r" and .filing.issues[1].state == "ambiguous")') || fail "missing @2: $(cat "$out")"
  rev=$(jq .planRev <<<"$rec")
  sha=$(jq -r .filing.digest <<<"$rec")
  [ "$sha" = "$(p_sha256 < "$j")" ] || fail "the Board did not get the hash of the journal"
  ! loop plan file "$PFID" --rev "$rev" --journal-sha "$sha" --at 2 --found https://github.com/o/r/issues/100101 > "$out" 2>&1 &&
    grep -q 'another issue of its journal' "$out" && [ "$sha" = "$(p_sha256 < "$j")" ] || fail "wrong link changed @2: $(cat "$out")"
  ! loop plan file "$PFID" --rev "$rev" --journal-sha "$sha" --at 2 --not-filed > "$out" 2>&1 &&
    [ "$(pf_journal '[.issues[].state]')" = '["filed","filed","ambiguous"]' ] || fail "no stop at @3: $(cat "$out")"
  next=$(p_sha256 < "$j")
  ! loop plan file "$PFID" --rev "$rev" --journal-sha "$sha" --at 3 --not-filed > "$out" 2>&1 &&
    ! loop plan file "$PFID" --rev "$rev" --journal-sha "$next" --at 2 --not-filed > "$out" 2>&1 &&
    [ "$next" = "$(p_sha256 < "$j")" ] && [ "$(wc -l < "$STUB/filed")" = 2 ] || fail "a stale answer settled @3"
  loop plan file "$PFID" --rev "$rev" --journal-sha "$next" --at 3 --not-filed > "$out" 2>&1 &&
    [ "$(jq -s 'map(.title)' -c "$STUB/filed")" = "$(pf_journal '[.issues[].title]')" ] || fail "continued filing repeated a create: $(cat "$out")"
}

# Bug it catches: a resumed filing (planissues --filed, as pfplanissues() runs it) made the Data check of its frozen
# bodies, so a mockup issue frozen before the `read again:` rule (no range, no trigger) and not yet filed, as after a
# create that timed out and `plan file <id> --not-filed`, refused it and the rest of the plan was never filed.
t_planfiledolddata() {
  local old
  pf_setup
  old=${PFB3/' (M1-M5)'/} old=${old/'part 2; read again: page load only'/'#12'}
  loop planissues "$T/$CASE/plan.md" --mockup "$T/$CASE/ui.html" --filed 100101 Umbrella "$PFB1" Start "$old" Store "$PFB2" > "$T/$CASE/out" 2>&1 \
    && [ "$(jq -r .title "$STUB/filed" 2>/dev/null | paste -sd,)" = Start,Store ] \
    || fail "a resumed filing refused a frozen issue made before the Data rule, or did not file the rest: $(cat "$T/$CASE/out" "$STUB/filed" 2>/dev/null)"
}

# Bug it catches: the Board's File sent only the plan's id, so a batch that another session drafted again and had
# reviewed after the owner preflighted and confirmed rev r was frozen and filed in its place. `plan file --rev r` must
# refuse once the plan is past r, file nothing and keep no filing; on the rev it is at, it files.
t_planfilerev() {
  local r
  pf_setup
  r=$(jq .planRev "$ST/plans/$PFID/plan.json")
  pf_batch "${PFB2/'The batch is kept.'/'The batch is kept, drafted again.'}" "$PFB3"  # the redraft, then its review
  ! loop plan file "$PFID" --rev "$r" > "$T/$CASE/out" 2>&1 && grep -q "is at planRev $((r + 1)), not $r" "$T/$CASE/out" \
    || fail "plan file --rev $r did not refuse the batch drafted again at rev $((r + 1)): $(cat "$T/$CASE/out")"
  pf_nowrite "plan file --rev of a plan that changed since"
  loop plan file "$PFID" --rev "$((r + 1))" > "$T/$CASE/out" 2>&1 && [ "$(wc -l < "$STUB/filed")" = 3 ] \
    || fail "plan file --rev $((r + 1)), the rev the plan is at, did not file its 3 issues: $(cat "$T/$CASE/out")"
}

# Issue 3237 (B10). Bug it catches: a filing that goes on, whose planissues refused the issues left before it asked a
# create (exit 2: here the frozen @2 has no `## Cause`), marked @2 ambiguous, so the owner was sent to look on GitHub
# for an issue never asked.
t_planfilerefusedon() {
  local f
  pf_setup
  pf_plain
  pf_batch "$PFB2" "$PFB3N" 'del(.mockup) | .plan = "plain"'
  # stub: the second create reaches GitHub, then ends as a gh stopped at its time limit (exit 124), with no link
  echo '[ "$n" != 100102 ] || { echo "gh: timed out" >&2; exit 124; }' > "$STUB/create-cmd"
  ! loop plan file "$PFID" > "$T/$CASE/out" 2>&1 && [ "$(pf_journal '[.issues[] | .state]')" = '["filed","ambiguous","unfiled"]' ] \
    || fail "the filing whose second create timed out did not stop with @2 ambiguous: $(cat "$T/$CASE/out")"
  rm -f "$STUB/create-cmd"
  f=$ST/plans/$PFID/filing/batch.json
  jq '.issues[1].body |= sub("## Cause\n"; "")' "$f" > "$T/$CASE/batch.json" && chmod u+w "$f" && cat "$T/$CASE/batch.json" > "$f" && chmod a-w "$f" \
    || fail "the frozen @2 could not be given no Cause section"
  ! loop plan file "$PFID" --not-filed > "$T/$CASE/out" 2>&1 && grep -q 'refused the issues left before it asked a create, so none is ambiguous' "$T/$CASE/out" \
    && [ "$(pf_journal '[.state, [.issues[] | .state]]')" = '["stopped",["filed","unfiled","unfiled"]]' ] \
    || fail "a refusal before any create of a filing that goes on marked an issue ambiguous: $(cat "$T/$CASE/out"; pf_journal .)"
}

# Issue 3237 (B9). Bug it catches: a body over the 128 KiB one argument may be on Linux failed the exec of planissues,
# so the preflight said "Argument list too long" and named no issue to make smaller.
t_planfilebigbody() {
  pf_setup
  pf_batch "$PFB2$(head -c 140000 /dev/zero | tr '\0' x)" "$PFB3"
  ! loop plan preflight "$PFID" > "$T/$CASE/out" 2>&1 && grep -q 'issue @2 of the batch is over 131071 bytes' "$T/$CASE/out" \
    && ! grep -q 'Argument list too long' "$T/$CASE/out" || fail "the preflight of a body over 128 KiB did not name @2: $(tail -c 1000 "$T/$CASE/out")"
  # At the byte limit preflight used to fail in the split check. Use real jq to exercise the OS argument limit.
  pf_batch "$PFB2$(head -c $((131071 - ${#PFB2})) /dev/zero | tr '\0' x)" "$PFB3"
  BASH_ENV='' loop plan preflight "$PFID" > "$T/$CASE/out" 2>&1 \
    || fail "preflight refused a body at the byte limit: $(tail -c 1000 "$T/$CASE/out")"
}

# Self-heals entry h8c256b89d10a (B7). Bug it catches (planfiling(), lib/planrun.sh): a legacy done filing journal
# written before ready was recorded emitted ready: null in plan list, so the Board's filingOf() rejected it as a shape
# error; a non-done journal missing ready must keep ready: null.
t_planfilinglegacyready() {
  local j got
  pf_setup
  loop plan file "$PFID" > "$T/$CASE/out" 2>&1 || fail "initial filing failed: $(cat "$T/$CASE/out")"
  j=$ST/plans/$PFID/filing/journal.json
  jq -c '.issues |= map(del(.ready))' "$j" > "$j.new" && mv -f "$j.new" "$j" || fail "strip ready"
  got=$(loop plan list | jq -c '.[0].filing | [.state, (.issues | map(.ready))]')
  [ "$got" = '["done",[true,true,true]]' ] || fail "legacy done journal without ready did not project ready: true: $got"
  jq -c '.state = "stopped"' "$j" > "$j.new" && mv -f "$j.new" "$j" || fail "mark stopped"
  got=$(loop plan list | jq -c '.[0].filing | [.state, (.issues | map(.ready))]')
  [ "$got" = '["stopped",[null,null,null]]' ] || fail "non-done journal without ready should keep ready: null: $got"
}
