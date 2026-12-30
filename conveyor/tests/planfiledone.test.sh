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
# The case helpers: pf_setup, pf_setup_plain, pf_batch, pf_round, pf_nowrite and pf_journal.
. "$(dirname "${BASH_SOURCE[0]}")/helpers/planfile.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/deps.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/needsrows.sh"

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

# Bug it catches: pfplanissues() ran bash conveyor.sh planissues ... --check in a second engine process even though
# plan.sh already loaded the engine libraries.
t_planpreflightnospawn() {
  local wbin=$T/$CASE/wbin log=$T/$CASE/conveyor.log real_bash out=$T/$CASE/out xtrace=$T/$CASE/xtrace dups
  pf_setup
  real_bash=$(command -v bash) || fail "missing bash on PATH"
  mkdir -p "$wbin" || fail "could not prepare bash wrapper dir"
  printf '#!/bin/sh\ncase "$1" in */conveyor.sh) printf "%%s\\n" "$*" >> %q;; esac\nexec %q "$@"\n' "$log" "$real_bash" > "$wbin/bash"
  chmod +x "$wbin/bash" && : > "$log" || fail "could not install bash wrapper"
  PATH="$wbin:$PATH" CONVEYOR_MAIN=$R CONVEYOR_CARDS=$T/$CASE/cards bash "$SRC/conveyor.sh" plan preflight "$PFID" > "$out" 2>&1 \
    || fail "plan preflight failed: $(cat "$out")"
  grep -q "plan $PFID passes each check of its filing; nothing filed" "$out" || fail "unexpected preflight output: $(cat "$out")"
  [ "$(wc -l < "$log")" = 1 ] && grep -q 'conveyor\.sh plan preflight ' "$log" && ! grep -q ' planissues ' "$log" \
    || fail "plan preflight started a second conveyor.sh process: $(cat "$log")"
  # Verify parts.sh does not re-source issueform.sh or splithelpers.sh (already loaded by plan.sh).
  BASH_XTRACEFD=7 PS4='+ ' CONVEYOR_MAIN=$R CONVEYOR_CARDS=$T/$CASE/cards bash -x "$SRC/conveyor.sh" plan preflight "$PFID" > "$out" 2>&1 7> "$xtrace" \
    || fail "plan preflight trace failed: $(cat "$out")"
  grep -qE '^\++ \. .*/commands/parts\.sh planissues ' "$xtrace" || fail "trace did not capture parts.sh sourcing"
  dups=$(awk '/^\++ \. .*\/commands\/parts\.sh planissues / { on = 1 } on && /^\++ \. .*\/(issueform|splithelpers)\.sh$/ { sub(/^\++ /, ""); print }' "$xtrace")
  [ -z "$dups" ] || fail "parts.sh re-sourced already-loaded libraries: $dups"
  pf_nowrite "plan preflight"
  : > "$log"
  PATH="$wbin:$PATH" CONVEYOR_MAIN=$R CONVEYOR_CARDS=$T/$CASE/cards bash "$SRC/conveyor.sh" plan file "$PFID" > "$out" 2>&1 \
    || fail "plan file failed: $(cat "$out")"
  ! grep -q ' planissues .* --check ' "$log" && grep -q ' planissues ' "$log" \
    || fail "plan file did not run --check in-process and filing in a second conveyor.sh: $(cat "$log")"
}

# Bug it catches: running planissues --check in a subshell bypassed execve, so a batch of 40 valid issues under
# PFARGMAX that together exceed ARG_MAX passed preflight, then plan file wrote a journal and marked @1 ambiguous.
t_planpreflightargmax() {
  local pad out=$T/$CASE/out rc argmax sz
  pf_setup_plain
  argmax=$(getconf ARG_MAX) || fail "getconf ARG_MAX failed"
  # Keep each body under the 131071-byte single-argument limit while pushing all 40 past ARG_MAX.
  sz=$((argmax / 40 + 8000))
  [ "$sz" -ge 60000 ] || sz=60000
  [ "$sz" -le 131071 ] || sz=131071
  pad=$(head -c "$((sz - ${#PFB2}))" /dev/zero | tr '\0' x)
  printf '%s' "$PFB2$pad" > "$T/$CASE/b2" && printf '%s' "$PFB3N" > "$T/$CASE/b3" || fail "could not write padded bodies"
  jq -nc --arg b1 "$PFB1" --rawfile b2 "$T/$CASE/b2" --rawfile b3 "$T/$CASE/b3" \
    '{plan: "plain", issues: ([{title: "Plan stepper", body: $b1}, {title: "Plan batch store", body: $b2}] + [range(3; 40) | {title: "Part \(.)", body: $b2}] + [{title: "Start button", body: $b3}])}' > "$T/$CASE/batch.json" \
    || fail "could not write 40-issue batch"
  pf_put decision batch "$T/$CASE/batch.json"
  rc=0
  ( [ "$argmax" -le 2097152 ] || ulimit -s 8192; loop plan preflight "$PFID" ) > "$out" 2>&1 || rc=$?
  [ "$rc" = 126 ] && grep -q 'bash: Argument list too long' "$out" && ! grep -q 'over 131071 bytes' "$out" \
    || fail "plan preflight did not refuse a batch over ARG_MAX (exit $rc): $(tail -c 500 "$out")"
  rc=0
  ( [ "$argmax" -le 2097152 ] || ulimit -s 8192; loop plan file "$PFID" ) > "$out" 2>&1 || rc=$?
  [ "$rc" = 126 ] && [ ! -e "$ST/plans/$PFID/filing/journal.json" ] \
    || fail "plan file did not refuse over ARG_MAX before writing a journal (exit $rc): $(tail -c 500 "$out")"
  pf_nowrite "plan preflight and plan file over ARG_MAX"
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
  # A batch stored by hand has no draftOf and must still pass both commands.
  loop plan preflight "$PFID" || fail "preflight refused a hand-written batch"
  loop plan file "$PFID" --rev "$((r + 1))" > "$T/$CASE/out" 2>&1 && [ "$(wc -l < "$STUB/filed")" = 3 ] \
    || fail "plan file --rev $((r + 1)), the rev the plan is at, did not file its 3 issues: $(cat "$T/$CASE/out")"
}

# Issue 3237 (B10). Bug it catches: a filing that goes on, whose planissues refused the issues left before it asked a
# create (exit 2: here the frozen @2 has no `## Cause`), marked @2 ambiguous, so the owner was sent to look on GitHub
# for an issue never asked.
t_planfilerefusedon() {
  local f
  pf_setup_plain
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

pf_attach_stub() {
  local real_gh
  wbin=$T/$CASE/wbin
  real_gh=$(command -v gh) || fail "missing gh stub on PATH"
  mkdir -p "$wbin" || fail "could not prepare attachment stub"
  # stub: wrap the harness gh stub to record whether loop.wake exists during sub_issues and optionally fail attach
  cat > "$wbin/gh" <<EOF
#!/usr/bin/env bash
if [ "\${1:-}" = api ] && [[ "\${2:-}" == repos/*/sub_issues ]]; then
  if [ -e "$ST/loop.wake" ]; then echo yes >> "$T/$CASE/sub-wake"; else echo no >> "$T/$CASE/sub-wake"; fi
  if [ -e "$T/$CASE/fail-sub" ]; then echo "attach failed" >&2; exit 1; fi
fi
exec "$real_gh" "\$@"
EOF
  chmod +x "$wbin/gh" || fail "could not install attachment stub"
}

# Bug it catches (#3928, E7): planissues and plan file filed issues without touching loop.wake (even with no loop
# running), so the live watch feed waited up to GITHUB_EVERY instead of reading the issue list at once; a refusal
# before filing must not touch loop.wake; and planissues --umbrella must wait until after attaching children (and still
# touch loop.wake when an attach fails) so the feed does not read the umbrella with empty parts.
t_planfilewaketouch() {
  local wbin
  pf_setup_plain
  rm -f "$ST/loop.wake"
  ! loop planissues "$T/$CASE/plain.md" Umbrella "$PFB1" > "$T/$CASE/out" 2>&1 \
    || fail "planissues accepted a bad filing"
  [ ! -e "$ST/loop.wake" ] || fail "refused planissues touched loop.wake"

  loop planissues "$T/$CASE/plain.md" Umbrella "$PFB1" Start "$PFB2" Store "$PFB3N" > "$T/$CASE/out" 2>&1 \
    || fail "planissues failed: $(cat "$T/$CASE/out")"
  [ -e "$ST/loop.wake" ] || fail "planissues did not touch loop.wake with no loop running: $(cat "$T/$CASE/out")"

  pf_attach_stub
  rm -f "$ST/loop.wake" "$T/$CASE/sub-wake" "$STUB/subs"
  PATH="$wbin:$PATH" loop planissues "$T/$CASE/plain.md" --umbrella Umbrella "$PFB1" Start "$PFB2" Store "$PFB3N" > "$T/$CASE/out" 2>&1 \
    || fail "planissues --umbrella failed: $(cat "$T/$CASE/out")"
  [ "$(cat "$T/$CASE/sub-wake")" = $'no\nno' ] || fail "loop.wake touched before attach finished: $(cat "$T/$CASE/sub-wake")"
  [ -e "$ST/loop.wake" ] || fail "planissues --umbrella did not touch loop.wake after attaching"

  rm -f "$ST/loop.wake" "$T/$CASE/sub-wake"
  touch "$T/$CASE/fail-sub"
  ! PATH="$wbin:$PATH" loop planissues "$T/$CASE/plain.md" --umbrella Umbrella "$PFB1" Start "$PFB2" Store "$PFB3N" > "$T/$CASE/out" 2>&1 \
    || fail "planissues --umbrella ignored attach failure"
  [ -e "$ST/loop.wake" ] || fail "planissues --umbrella did not touch loop.wake on attach failure"

  rm -f "$ST/loop.wake"
  loop plan file "$PFID" > "$T/$CASE/out" 2>&1 \
    || fail "plan file failed: $(cat "$T/$CASE/out")"
  [ -e "$ST/loop.wake" ] || fail "plan file did not touch loop.wake with no loop running: $(cat "$T/$CASE/out")"
}

# Build each filing once, even when two cases start together. Only the stopped
# filing needs its held issues and tracker state to resume in the case's own repo.
pf_checkpoint() {
  local stage=$1
  { flock 9 && pf_copy "planfile_$stage" pf_make_checkpoint 9>&-; } 9>"$FIXTURE.planfile_$stage.lock" \
    || fail "could not copy the $stage filing"
}
pf_make_checkpoint() (
  CASE=${1#"$T/"}/_build
  export XDG_CONFIG_HOME=$1/_build/config
  pf_setup
  local out=$T/$CASE/out wbin got state=$1/case/${ST#"$T/$CASE/"}
  mkdir -p "$1/case" || fail "could not prepare the filing template"
  if [ "$stage" = "done" ]; then
    loop plan file "$PFID" > "$out" 2>&1 || fail "initial filing failed: $(cat "$out")"
  else
    pf_attach_stub
    touch "$T/$CASE/fail-sub" || fail "could not set up attachment failure"
    ! PATH="$wbin:$PATH" loop plan file "$PFID" --queue > "$out" 2>&1 || fail "expected stop when attach failed"
    got=$(pf_journal '[.state, .queue, .queued, [.issues[] | .ready]]')
    [ "$got" = '["stopped",true,null,[true,true,true]]' ] || fail "journal not stopped with ready issues: $got"
    mkdir -p "$1/case/stub" "$state" \
      && mv "$STUB/filed" "$1/case/stub/" \
      && mv "$ST/control.json" "$ST/control.json.heldat" "$state/" \
      || fail "could not keep the held issues"
  fi
  mv "$ST/plans" "$1/" && rm -rf "$1/_build" || fail "could not keep the $stage filing"
)

# Self-heals entry h8c256b89d10a (B7). Bug it catches (planfiling(), lib/planrun.sh): a legacy done filing journal
# written before ready was recorded emitted ready: null in plan list, so the Board's filingOf() rejected it as a shape
# error; a non-done journal missing ready must keep ready: null.
t_planfilinglegacyready() {
  local j got
  pf_checkpoint "done"
  j=$ST/plans/$PFID/filing/journal.json
  jq -c '.issues |= map(del(.ready))' "$j" > "$j.new" && mv -f "$j.new" "$j" || fail "strip ready"
  got=$(loop plan list | jq -c '.[0].filing | [.state, (.issues | map(.ready))]')
  [ "$got" = '["done",[true,true,true]]' ] || fail "legacy done journal without ready did not project ready: true: $got"
  jq -c '.state = "stopped"' "$j" > "$j.new" && mv -f "$j.new" "$j" || fail "mark stopped"
  got=$(loop plan list | jq -c '.[0].filing | [.state, (.issues | map(.ready))]')
  [ "$got" = '["stopped",[null,null,null]]' ] || fail "non-done journal without ready should keep ready: null: $got"
}

# D1. Bug it catches: `plan file <id> --queue` released before all issues were held, attached and had mockups, released
# children in separate writes, skipped a child with Depends on:, released the parent umbrella, or left the parent out of
# startSeen and planHeld, so it looked new or appeared in the owner's handHeld list.
t_planfilequeue() {
  local out=$T/$CASE/out snap got snapf=$T/$CASE/snap.json rows=$T/$CASE/rows now
  pf_setup
  pf_batch "$PFB2" "$PFB3"$'\n\nDepends on: @2'
  # stub: snapshot state inside control release's openissues() read (one call per control release write)
  cat > "$STUB/list-cmd" <<EOF
echo "\$*" >> "\$STUB/rel-list"
sub=\$(cat "\$STUB/subs" 2>/dev/null || :)
mk=false; [ ! -f "$ST/mockups/100103.html" ] || mk=true
jq -cn --slurpfile c "$ST/control.json" --slurpfile f "\$STUB/filed" --arg s "\$sub" --argjson m "\$mk" \
  '{held: \$c[0].held, startSeen: \$c[0].startSeen, planHeld: \$c[0].planHeld, handHeld: \$c[0].handHeld, filed: (\$f | map(.number)), subs: (\$s | split("\n") | map(select(. != ""))), mockup: \$m}' >> "\$STUB/rel-snap"
EOF
  loop plan file "$PFID" --queue > "$out" 2>&1 || fail "plan file --queue failed: $(cat "$out")"
  [ "$(wc -l < "$STUB/rel-list")" = 1 ] || fail "control release did not run in one write: $(wc -l < "$STUB/rel-list")"
  snap=$(cat "$STUB/rel-snap")
  jq -e '(.filed == [100101, 100102, 100103]) and (([100101, 100102, 100103] - .held) == []) and (.startSeen == [100101]) and (.handHeld == null) and (.planHeld == [100101]) and (.subs == ["100101 100102", "100101 100103"]) and .mockup' <<<"$snap" > /dev/null \
    || fail "release ran before parent was held in startSeen/planHeld and all issues were created held, attached and had mockups: $snap"
  rm -f "$STUB/list-cmd"
  got=$(jq -c '[.held, (.released | keys), (.released["100102"] == .released["100103"]), (([100101, 100102, 100103] - .startSeen) == []), .planHeld]' "$ST/control.json")
  [ "$got" = '[[100101],["100102","100103"],true,true,[100101]]' ] || fail "control record after --queue is wrong: $got ($(cat "$ST/control.json"))"
  got=$(jq -sc '[map([.issue, .by])]' "$ST/holds-dropped.jsonl")
  [ "$got" = '[[[100102,"owner"],[100103,"owner"]]]' ] || fail "holds-dropped.jsonl did not record both children released by owner: $got"
  got=$(loop plan list | jq -c '.[0].filing | [.state, .queue, (.queued | type == "string" and test("^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$"))]')
  [ "$got" = '["done",true,true]' ] || fail "plan list filing fields wrong after --queue: $got"
  grep -q '#100101 held as the parent, 2 queued' "$out" || fail "receipt missing parent/queued summary: $(cat "$out")"
  # Parent #100101 must have reason {"kind":"you"} without "new" and no newheld watcher row, both before and after adopt().
  jq -sc 'map(. + {createdAt: "2026-12-01T00:00:00Z", state: "OPEN", author: {login: "owner"}, authorAssociation: "OWNER"})' "$STUB/filed" > "$STUB/issues.json"
  for step in "before adopt" "after adopt"; do
    if [ "$step" = "after adopt" ]; then
      readopen
      got=$(jq -c '[.held, (([100101, 100102, 100103] - .startSeen) == []), .planHeld]' "$ST/control.json")
      [ "$got" = '[[100101],true,[100101]]' ] || fail "control record after adopt() lost parent planHeld/startSeen: $got"
    fi
    loop snapshot --fresh > "$snapf" 2>&1 || fail "snapshot --fresh ($step) failed: $(cat "$snapf")"
    got=$(jq -c '[.open.held[] | select(.issue == 100101) | .reasons[] | select(.kind == "you")]' "$snapf")
    [ "$got" = '[{"kind":"you"}]' ] || fail "parent held reason ($step) should be you without new: $got"
    now=$(jq -r '.health.time | fromdate' "$snapf")
    needsrows "$snapf" "$now" > "$rows" || fail "needsrows ($step) failed: $(cat "$rows")"
    ! grep -q $'^newheld:100101\t' "$rows" || fail "watcher emitted newheld for parent ($step): $(cat "$rows")"
  done
  # A second parent hold when already in planHeld changes nothing.
  cp "$ST/control.json" "$T/$CASE/c0"
  [ ! -f "$ST/control.json.heldat" ] || cp "$ST/control.json.heldat" "$T/$CASE/h0"
  fx_in 'CONVEYOR_HOLDBY=plan locked control hold 100101'
  [ "$RC" = 0 ] || fail "second CONVEYOR_HOLDBY=plan hold failed (exit $RC): $(cat "$T/$CASE/run.out")"
  cmp -s "$T/$CASE/c0" "$ST/control.json" || fail "second parent hold changed control.json"
  if [ -f "$T/$CASE/h0" ]; then cmp -s "$T/$CASE/h0" "$ST/control.json.heldat" || fail "second parent hold changed heldat"; fi
  loop control hold 100102 >/dev/null || fail "owner could not hold a released child"
  jq -e '.handHeld == [100102] and .planHeld == [100101]' "$ST/control.json" >/dev/null \
    || fail "owner hold and plan parent share an origin: $(cat "$ST/control.json")"
}

# Bug it catches: a single-issue batch filed with --queue was treated as a parent umbrella and stayed held, or was put
# in handHeld.
t_planfilequeuesingle() {
  local out=$T/$CASE/out b got
  pf_setup_plain
  printf '%s\n' '# Plan' '' '## Work items' '' '- Store the plan batch.' > "$T/$CASE/one.md"
  loop plan artifact "$PFID" decision one "$T/$CASE/one.md" > /dev/null || fail "one.md could not be stored"
  b=$(jq -cn --arg b "$PFB2" '{plan: "one", issues: [{title: "Plan batch store", body: $b}]}')
  printf '%s\n' "$b" > "$T/$CASE/batch.json"
  pf_put decision batch "$T/$CASE/batch.json"
  pf_round '[]'
  loop plan file "$PFID" --queue > "$out" 2>&1 || fail "single-issue plan file --queue failed: $(cat "$out")"
  got=$(jq -c '[.held, (.released | keys), (([100101] - .startSeen) == []), .handHeld]' "$ST/control.json")
  [ "$got" = '[[],["100101"],true,null]' ] || fail "single issue was not released or entered handHeld: $got"
  got=$(pf_journal '[.state, .queue, (.queued != null)]')
  [ "$got" = '["done",true,true]' ] || fail "single-issue journal wrong: $got"
  grep -q '1 issue queued' "$out" || fail "single-issue receipt missing queued: $(cat "$out")"
}

# Bug it catches: `plan file --queue` released an issue stating no live benefit, or failed to name it in the receipt.
t_planfilequeuebenefit() {
  local out=$T/$CASE/out got
  pf_setup
  pf_batch "${PFB2/'Benefit: no batch is lost.'/'Benefit: Not measured.'}" "$PFB3"
  loop plan file "$PFID" --queue > "$out" 2>&1 || fail "plan file --queue with benefit hold failed: $(cat "$out")"
  got=$(jq -c '[.held, (.released | keys)]' "$ST/control.json")
  [ "$got" = '[[100101,100102],["100103"]]' ] || fail "benefit-hold issue @2 was released or @3 was not: $got"
  got=$(pf_journal '[.state, .queue, (.queued != null)]')
  [ "$got" = '["done",true,true]' ] || fail "journal not done with queued set after benefit hold: $got"
  grep -q 'held for no live benefit: @2 (#100102)' "$out" && grep -q '1 queued' "$out" \
    || fail "receipt did not name @2 as held for no live benefit and 1 queued: $(cat "$out")"
}

# D2. Bug it catches: when the second create failed, an earlier issue was released, or continuing the filing without
# --queue lost the journal's queue: true value or duplicated a create.
t_planfilequeuecreatefail() {
  local out=$T/$CASE/out got
  pf_generated
  # stub: time out on the second create so @2 is ambiguous on the first run
  echo '[ "$n" != 100102 ] || { echo "gh: timed out" >&2; exit 124; }' > "$STUB/create-cmd"
  ! loop plan file "$PFID" --queue > "$out" 2>&1 || fail "expected stop when second create failed"
  got=$(pf_journal '[.state, .queue, .queued, [.issues[] | .state]]')
  [ "$got" = '["stopped",true,null,["filed","ambiguous","unfiled"]]' ] || fail "journal wrong after create failure: $got"
  got=$(jq -c '[.held, .released]' "$ST/control.json")
  [ "$got" = '[[100101],{}]' ] || fail "@1 did not stay held with nothing released on failed create: $got"
  [ ! -e "$ST/holds-dropped.jsonl" ] || fail "something was released after create failure"
  rm -f "$STUB/create-cmd"
  # A later pick must not block recovery of the frozen issues.
  loop plan pick "$PFID" D1 B || fail "change the pick after the filing stopped"
  loop plan file "$PFID" --not-filed > "$out" 2>&1 || fail "continue filing failed: $(cat "$out")"
  [ "$(wc -l < "$STUB/filed")" = 3 ] || fail "continue filing duplicated a create: $(cat "$STUB/filed")"
  got=$(jq -c '[.held, (.released | keys)]' "$ST/control.json")
  [ "$got" = '[[100101],["100102","100103"]]' ] || fail "continue filing did not keep queue: true and release children: $got"
  got=$(pf_journal '[.state, .queue, (.queued != null)]')
  [ "$got" = '["done",true,true]' ] || fail "journal wrong after continue filing: $got"
}

# D3. Bug it catches: when `control release` was refused, the journal did not record stopped with the reason, issues
# were unheld, or the next run re-filed them instead of retrying only the release.
t_planfilequeuerefused() {
  local out=$T/$CASE/out got
  pf_checkpoint stopped
  # stub: fail gh issue list so control release refuses in relsums() with a readable reason
  echo 'echo "release blocked by test stub" >&2; exit 1' > "$STUB/list-cmd"
  ! loop plan file "$PFID" --queue > "$out" 2>&1 || fail "expected failure when control release is refused"
  got=$(pf_journal '[.state, .queue, .queued, (.reason | contains("could not release #100102, #100103") and contains("cannot read the open issues"))]')
  [ "$got" = '["stopped",true,null,true]' ] || fail "journal did not stop with refusal reason: $(pf_journal .)"
  got=$(jq -c '[.held, .released]' "$ST/control.json")
  [ "$got" = '[[100101,100102,100103],{}]' ] || fail "issues did not stay held after release refusal: $got"
  rm -f "$STUB/list-cmd"
  loop plan file "$PFID" > "$out" 2>&1 || fail "retry after release refusal failed: $(cat "$out")"
  [ "$(wc -l < "$STUB/filed")" = 3 ] || fail "retry filed issues again: $(wc -l < "$STUB/filed")"
  got=$(jq -c '[.held, (.released | keys)]' "$ST/control.json")
  [ "$got" = '[[100101],["100102","100103"]]' ] || fail "retry did not release children while keeping parent held: $got"
  got=$(pf_journal '[.state, .queue, (.queued != null), .reason]')
  [ "$got" = '["done",true,true,null]' ] || fail "journal not done after retry release: $got"
}

# Bug it catches: when the queue step's parent hold failed, the filing did not stop with the reason or released parts
# anyway, or a second run could not finish the filing without re-filing.
t_planfilequeueholdfail() {
  local out=$T/$CASE/out got
  pf_checkpoint stopped
  mkdir "$ST/control.json.lock"
  ! loop plan file "$PFID" > "$out" 2>&1 || { rmdir "$ST/control.json.lock"; fail "expected failure when parent hold lock cannot be taken"; }
  rmdir "$ST/control.json.lock"
  grep -q 'could not hold parent #100101' "$out" || fail "error output did not name parent hold failure: $(cat "$out")"
  got=$(pf_journal '[.state, .queue, .queued, (.reason | contains("could not hold parent #100101") and contains("lock"))]')
  [ "$got" = '["stopped",true,null,true]' ] || fail "journal did not stop with parent hold reason: $(pf_journal .)"
  got=$(jq -c '[.held, .released, .handHeld]' "$ST/control.json")
  [ "$got" = '[[100101,100102,100103],{},null]' ] || fail "parent hold failure released a part or mutated handHeld: $got"
  loop plan file "$PFID" > "$out" 2>&1 || fail "second run after parent hold failure failed: $(cat "$out")"
  [ "$(wc -l < "$STUB/filed")" = 3 ] || fail "second run filed issues again: $(wc -l < "$STUB/filed")"
  got=$(jq -c '[.held, (.released | keys), (([100101, 100102, 100103] - .startSeen) == []), .planHeld]' "$ST/control.json")
  [ "$got" = '[[100101],["100102","100103"],true,[100101]]' ] || fail "second run did not record parent and release parts: $got"
  got=$(pf_journal '[.state, .queue, (.queued != null), .reason]')
  [ "$got" = '["done",true,true,null]' ] || fail "journal not done after second run: $got"
}

# D4. Bug it catches: `plan file <id>` without --queue released issues, wrote queue: true, or silently accepted
# --queue when resuming or retrying a filing that started without --queue.
t_planfilequeueno() {
  local out=$T/$CASE/out got
  pf_setup
  # stub: fail edit of #100103 once so we can verify --queue is refused on a stopped queue: false filing
  echo '[ "$n" != 100103 ] || [ ! -e "$STUB/edit-fail" ] || { echo "gh: timed out" >&2; exit 124; }' > "$STUB/edit-cmd"
  touch "$STUB/edit-fail"
  ! loop plan file "$PFID" > "$out" 2>&1 || fail "expected stop on edit failure"
  ! loop plan file "$PFID" --queue > "$out" 2>&1 && grep -q 'started without --queue' "$out" \
    || fail "--queue was not refused on a stopped queue: false filing: $(cat "$out")"
  rm -f "$STUB/edit-fail"
  loop plan file "$PFID" > "$out" 2>&1 || fail "plan file without --queue failed: $(cat "$out")"
  got=$(jq -c '[.held, .released]' "$ST/control.json")
  [ "$got" = '[[100101,100102,100103],{}]' ] || fail "plan file without --queue released something: $got"
  [ ! -e "$ST/holds-dropped.jsonl" ] || fail "holds-dropped.jsonl written without --queue"
  got=$(loop plan list | jq -c '.[0].filing | [.state, .queue, .queued]')
  [ "$got" = '["done",false,null]' ] || fail "plan list filing wrong without --queue: $got"
  ! loop plan file "$PFID" --queue > "$out" 2>&1 && grep -q 'filed already without --queue' "$out" \
    || fail "--queue was not refused on a done queue: false filing: $(cat "$out")"
}

# Bug it catches (planfiling(), lib/planrun.sh): legacy journals missing queue/queued did not default to false/null,
# or a journal marked done with queue: true and queued: null was reported as done instead of stopped.
t_planfilingqueued() {
  local j got
  pf_checkpoint "done"
  j=$ST/plans/$PFID/filing/journal.json
  jq -c 'del(.queue, .queued)' "$j" > "$j.new" && mv -f "$j.new" "$j" || fail "strip queue/queued"
  got=$(loop plan list | jq -c '.[0].filing | [.state, .queue, .queued]')
  [ "$got" = '["done",false,null]' ] || fail "legacy journal missing queue/queued did not default: $got"
  jq -c '.queue = true | .queued = null' "$j" > "$j.new" && mv -f "$j.new" "$j" || fail "set queue true queued null"
  got=$(loop plan list | jq -c '.[0].filing | [.state, .queue, .queued]')
  [ "$got" = '["stopped",true,null]' ] || fail "done journal with queue: true and queued: null should read stopped: $got"
}

# Bug it catches (E1): `plan file <id> --queue` ran its child `control release` from $MAIN instead of $CALLED, so in a
# Fast lane worktree it skipped both lanefastcheck()'s project check and lanefastlog()'s rulings.jsonl row.
t_planfilequeuefast() {
  local out=$T/$CASE/out fl other=$T/$CASE/other ofl=$T/$CASE/other-fast-lane rl got
  pf_checkpoint stopped
  rl=$ST/foreman/rulings.jsonl
  fl=$R-fast-lane
  git -C "$R" config extensions.worktreeConfig true || fail "worktreeConfig failed"
  git -C "$R" worktree add -q -b fast-lane "$fl" HEAD || fail "fast lane worktree add failed"
  git -C "$fl" config --worktree protocol.allow never || fail "fast lane protocol.allow failed"
  mkdir -p "$other"
  git -C "$other" init -q && git -C "$other" -c user.name=t -c user.email=t@example.com commit -q --allow-empty -m init || fail "other init failed"
  git -C "$other" config extensions.worktreeConfig true || fail "other worktreeConfig failed"
  git -C "$other" worktree add -q -b fast-lane "$ofl" HEAD || fail "other fast lane worktree add failed"
  git -C "$ofl" config --worktree protocol.allow never || fail "other fast lane protocol.allow failed"

  # 1. From another project's Fast lane, the release step is refused and nothing is released or logged.
  ! (cd "$ofl" && loop plan file "$PFID" --queue) > "$out" 2>&1 || fail "foreign fast lane plan file --queue should fail: $(cat "$out")"
  got=$(pf_journal '[.state, .queue, .queued, (.reason | contains("only for its own project"))]')
  [ "$got" = '["stopped",true,null,true]' ] || fail "foreign fast lane release did not stop with project refusal: $(pf_journal .)"
  got=$(jq -c '[.held, .released]' "$ST/control.json")
  [ "$got" = '[[100101,100102,100103],{}]' ] || fail "issues did not stay held on foreign fast lane refusal: $got"
  [ ! -e "$rl" ] || fail "foreign fast lane refusal wrote rulings.jsonl: $(cat "$rl")"

  # 2. From this project's own Fast lane, retry releases the children without re-filing and logs source lane-fast.
  (cd "$fl" && loop plan file "$PFID") > "$out" 2>&1 || fail "own fast lane retry failed: $(cat "$out")"
  [ "$(wc -l < "$STUB/filed")" = 3 ] || fail "own fast lane retry filed issues again: $(wc -l < "$STUB/filed")"
  got=$(jq -c '[.held, (.released | keys)]' "$ST/control.json")
  [ "$got" = '[[100101],["100102","100103"]]' ] || fail "own fast lane did not release children: $got"
  [ -s "$rl" ] || fail "own fast lane release was not logged to $rl"
  jq -e '.source == "lane-fast" and .pick == "lane-fast" and .action == "release" and .issues == [100102, 100103]' "$rl" > /dev/null \
    || fail "unexpected fast lane release ruling row: $(cat "$rl")"
  got=$(pf_journal '[.state, .queue, (.queued != null), .reason]')
  [ "$got" = '["done",true,true,null]' ] || fail "journal not done after own fast lane release: $got"
}

# Bug it catches (E2, h79f88b3c5bb7): declinedbuild(), healsharmone() (unheld), healsbatchone() (unheld/unqueued),
# and healsholdnow() (held/queued batches, held harm moves, release-scan.sh) created GitHub issues without calling
# waketouch, so the live watch feed waited up to GITHUB_EVERY instead of reading the new issue at once.
t_boardfilewaketouch() {
  pf_setup
  # 1. Refused declinedbuild() must not touch loop.wake.
  rm -f "$ST/loop.wake"
  ! loop declined build d-missing > "$T/$CASE/out" 2>&1 || fail "declinedbuild accepted missing id"
  [ ! -e "$ST/loop.wake" ] || fail "refused declinedbuild touched loop.wake"

  # 2. Successful declinedbuild() must touch loop.wake with no loop running.
  fx_in 'declined c1 100101 judge "no" "finding one" > /dev/null || exit 1
    id=$(stdb ask lines declined | jq -r .id)
    rm -f "$ST/loop.wake"
    declinedbuild "$id" || exit 1
    [ -e "$ST/loop.wake" ] && echo "declined: woke" || echo "declined: missed"'
  grep -qx 'declined: woke' "$T/$CASE/run.out" || fail "declinedbuild did not touch loop.wake: $(cat "$T/$CASE/run.out")"

  # 3. Unheld healsharmone(), unheld/unqueued healsbatchone(), and healsholdnow() (with queue/hold) touch loop.wake;
  #    empty healsholdnow() does not.
  fx_in '. "$HERE/lib/heals.sh" || exit 1
    rm -f "$ST/loop.wake"
    ( hold=(); queue=(); healsholdnow )
    [ ! -e "$ST/loop.wake" ] && echo "holdnow_empty: quiet" || echo "holdnow_empty: woke"
    # Bug it catches (E1): healsharm() and healsharmagain() never set queue; under set -u healsholdnow() must keep exit status and stay quiet.
    rm -f "$ST/loop.wake"
    rc=0; ( unset queue; hold=(); trap '\''healsholdnow "${hold[@]}"'\'' EXIT; exit 2 ) || rc=$?
    [ "$rc" -eq 2 ] && [ ! -e "$ST/loop.wake" ] && echo "holdnow_unset: quiet_rc2" || echo "holdnow_unset: rc=$rc"
    rm -f "$ST/loop.wake"
    ( hold=(); queue=(100101); healsholdnow ) >/dev/null 2>&1 || true
    [ -e "$ST/loop.wake" ] && echo "holdnow_queue: woke" || echo "holdnow_queue: missed"
    rm -f "$ST/loop.wake"
    ( noissue=0; pm=private; harmcap=""; id=h1; e=$(jq -cn "{id:\"h1\",card:\"c1\",issue:100101,finding:\"[P2] a.txt:1 test finding\",effect:\"self-heals\",why:\"w\"}")
      onpipeline() { echo ""; }; healsharmone "[]"; ) >/dev/null 2>&1 || true
    [ -e "$ST/loop.wake" ] && echo "harmone_unheld: woke" || echo "harmone_unheld: missed"
    rm -f "$ST/loop.wake"
    ( noissue=0; lf="$SELFHEALS"; kind="Self-heals batch"; a="area:engine"; name=""; n=1; i=1; lvl=""; held=""; queued=""; hold=(); queue=()
      es=$(jq -cn "[{id:\"h2\",card:\"c1\",issue:100101,finding:\"[P2] a.txt:2 batch finding\",effect:\"self-heals\",why:\"w\"}]")
      healsbatchone "" ) >/dev/null 2>&1 || true
    [ -e "$ST/loop.wake" ] && echo "batchone_plain: woke" || echo "batchone_plain: missed"'
  local out; out=$(cat "$T/$CASE/run.out")
  grep -qx 'holdnow_empty: quiet' <<<"$out" || fail "empty healsholdnow touched loop.wake: $out"
  grep -qx 'holdnow_unset: quiet_rc2' <<<"$out" || fail "healsholdnow with unset queue failed or touched loop.wake: $out"
  grep -qx 'holdnow_queue: woke' <<<"$out" || fail "healsholdnow with queued issue did not touch loop.wake: $out"
  grep -qx 'harmone_unheld: woke' <<<"$out" || fail "unheld healsharmone did not touch loop.wake: $out"
  grep -qx 'batchone_plain: woke' <<<"$out" || fail "plain healsbatchone did not touch loop.wake: $out"
}
