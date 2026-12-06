#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 300
# Engine cases: `conveyor.sh heals fix` and `heals fix stop` (healsfix(), lib/healsfix.sh), the fix of the open comment
# and doc cleanups of the self-heals list by a fixer, two checks with no model, a judge and a second model, landed by
# land-branch with no review and no Test step. Each case runs the command itself: the fix is a runner in the background
# that the command starts, and what is under test is that runner's steps, its landing, its records and its marks.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/heals.sh"

# Main with src/a.sh and src/b.sh committed, each `#!`, a comment `# adds two` and a line of code; the pack's judge is
# Sonnet, so each model is one step: Haiku the fixer, Sonnet the judge, Opus the second model. The stub claude runs, in
# the session's worktree, $STUB/<step>.<id>.sh for each entry its prompt names, and answers that entry's line of
# $STUB/<step>.answers. Each call is noted in $STUB/asked as `<step> <ids>`. With $STUB/hold.<step> a pipe, a call of
# that step signals the event up and waits on that pipe, which nothing writes, until it is ended.
hfsetup() {
  local f
  setup '[]'
  mkdir -p "$R/src" && for f in a b; do printf '%s\n' '#!/usr/bin/env bash' '# adds two' 'echo $((1 + 1))' > "$R/src/$f.sh"; done \
    && git -C "$R" add src && git -C "$R" commit -qm 'src' || fail "main's src could not be committed"
  tune '.heals.fix.judge = "claude-sonnet-5-5"'
  : > "$ST/selfheals.jsonl"
  # stub: a claude session that edits and answers by entry id, as the fix's prompts name them, so each step's verdict is known
  cat > "$STUB/build" <<'EOF'
case " $* " in *" --model claude-haiku-5-5 "*) m=fixer ;; *" --model claude-sonnet-5-5 "*) m=judge ;; *" --model claude-opus-5-5 "*) m=second ;; *) exit 9 ;; esac
ids=$(grep -oE '^h-[a-z]+' "$STUB/brief")
echo "$m $(paste -sd' ' - <<<"$ids")" >> "$STUB/asked"
for i in $ids; do [ ! -f "$STUB/$m.$i.sh" ] || . "$STUB/$m.$i.sh"; done
[ ! -p "$STUB/hold.$m" ] || { echo up > "$STUB/up"; read -r _ < "$STUB/hold.$m"; }
a=$(for i in $ids; do grep "^$i " "$STUB/$m.answers"; done)
jq -cn --arg r "$a" '{type: "result", is_error: false, result: $r, usage: {input_tokens: 1000, cache_creation_input_tokens: 0, cache_read_input_tokens: 0, output_tokens: 100}}'
exit 0
EOF
}
# An open entry <id> of effect <effect> whose finding is <finding>.
hfentry() { jq -cn --arg i "$1" --arg e "$2" --arg f "$3" '{id: $i, time: "2026-12-01T00:00:00Z", card: "c1-7", issue: 7, repo: "r", area: null, finding: $f, why: "w", effect: $e, from: "review"}' >> "$ST/selfheals.jsonl"; }
# The stub's edit of <file> in the session's worktree, for <step> and <id>: its lines set to <line>...
hfedit() { printf '%s\n' "printf '%s\\n' $(printf '%q ' "${@:4}")> $3" > "$STUB/$1.$2.sh"; } # <step> <id> <file> <line>...
# <step>: the entries its calls were asked about, sorted: its sessions run side by side, in no set order.
hfasked() { grep "^$1 " "$STUB/asked" 2>/dev/null | cut -d' ' -f2- | tr ' ' '\n' | sort | paste -sd' ' -; }
hfrun() { # the fix, and its runner's end: it holds the list's check lock until it has written its records
  loop heals fix > "$T/$CASE/run.out" 2>&1; RC=$?
  [ "$RC" = 0 ] || fail "heals fix did not start (exit $RC): $(cat "$T/$CASE/run.out")"
  flock -w 200 "$ST/healscheck.lock" true || fail "the fix's runner did not end within 200 s: $(cat "$ST/healsfix.log" 2>&1)"
}
hfline() { jq -c "select(.id == \"$1\") | $2" "$ST"/healsfix-*.jsonl 2>/dev/null; } # <id> <jq filter>: of the entry's line of the run's file
hfwhy() { echo "record: $(cat "$ST/healsfix.json" 2>&1) run: $(cat "$ST"/healsfix-*.jsonl 2>&1) asked: $(cat "$STUB/asked" 2>&1) log: $(tail -c 2000 "$ST/healsfix.log" 2>&1)"; }

# The Done-when case (D1). h-a's file passes the proof and the judge; h-x is of effect self-heals, h-y's finding is no
# comment, and h-z names a file main does not have. Bug it catches: the passed change did not land on main or landed
# with a review or the Test step run, h-a stayed on the list or left it with no fix mark, an entry outside the rule was
# fixed, the run's file lost the comment before and after, or the record did not end done with its landing.
t_healsfix() {
  local h
  hfsetup
  hfentry h-a cleanup '[P3] src/a.sh:2 the comment says it adds two; it prints two'
  hfentry h-x self-heals '[P2] src/a.sh:3 the comment says nothing of the sum'
  hfentry h-y cleanup '[P3] src/b.sh:3 the sum is wrong'
  hfentry h-z cleanup '[P3] src/z.sh:1 the comment says z'
  hfedit fixer h-a src/a.sh '#!/usr/bin/env bash' '# prints two' 'echo $((1 + 1))'
  echo 'h-a FIXED: the comment now says it prints two.' > "$STUB/fixer.answers"; echo 'h-a correct: the comment now matches the code.' > "$STUB/judge.answers"
  h=$(git -C "$R" rev-parse HEAD)
  hfrun
  [ "$(hfasked fixer)" = h-a ] && [ "$(hfasked judge)" = h-a ] && [ -z "$(hfasked second)" ] || fail "the fixer and judge were not asked about h-a alone, or the second model was asked: $(hfwhy)"
  [ "$(git -C "$R" show HEAD:src/a.sh | sed -n 2p)" = '# prints two' ] && [ "$(git -C "$R" rev-parse HEAD~1)" = "$h" ] && git -C "$R" log -1 --format=%B | grep -q 'Self-heals fix' \
    || fail "main's head is not one commit of h-a's change on the commit the run started on: $(git -C "$R" log --oneline -3) $(hfwhy)"
  [ "$(jq -c 'select(.id == "h-a") | [.dropped.why, .fix.result]' "$ST/healsdropped.jsonl" 2>&1)" = '["fixed","fixed"]' ] && [ "$(heals .id | paste -sd' ' -)" = 'h-x h-y h-z' ] \
    || fail "h-a did not leave the list as fixed with its fix mark, or another entry left: $(cat "$ST/selfheals.jsonl" "$ST/healsdropped.jsonl" 2>&1)"
  [ -z "$(st 'select(.step == "review") | .card')" ] && [ "$(st 'select(.step == "test") | .result')" = skipped ] && [ "$(st 'select(.step == "landed") | .sha')" = "$(git -C "$R" rev-parse HEAD)" ] \
    || fail "the land-branch card had a review line, ran its Test step, or did not land main's head: $(cat "$ST/cards.jsonl")"
  [ "$(hfline h-a '[.result, .old, .new, .judge.grade, .fixer.verdict, .proof.pass]')" = '["fixed",["# adds two"],["# prints two"],"correct","FIXED",true]' ] \
    || fail "the run's file does not give h-a fixed with its comment before and after, its grade and its proof: $(hfwhy)"
  [ "$(jq -c '[.state, .counts.judgeLanded, .landing[0].landed, [.steps[] | [.name, .done, .of]], (.usd | numbers > 0)]' "$ST/healsfix.json")" = '["done",1,true,[["fixer",1,1],["checks",1,1],["judge",1,1],["second",0,0]],true]' ] \
    || fail "the record is not done with h-a landed by the judge's commit, its steps and its dollars: $(hfwhy)"
}

# A `#` line inside a here-document of a shell file changed (D2). Bug it catches: the change passed the proof as a
# comment and landed, the file was not put back before the second model read it, or h-a did not go to the second model.
t_healsfixheredoc() {
  local h
  hfsetup
  printf '%s\n' '#!/usr/bin/env bash' 'cat <<EOF' '# adds two' 'EOF' > "$R/src/a.sh" && git -C "$R" commit -qam doc || fail "main's here-document could not be committed"
  hfentry h-a cleanup '[P3] src/a.sh:3 the comment says it adds two'
  hfedit fixer h-a src/a.sh '#!/usr/bin/env bash' 'cat <<EOF' '# prints two' 'EOF'
  echo 'h-a FIXED: changed.' > "$STUB/fixer.answers"; echo 'h-a NOTCOMMENT: the line is text of a here-document.' > "$STUB/second.answers"
  printf '%s\n' '! grep -q "prints two" src/a.sh || echo seen >> "$STUB/second-saw-fixer"' > "$STUB/second.h-a.sh"
  h=$(git -C "$R" rev-parse HEAD)
  hfrun
  [ -z "$(hfasked judge)" ] && [ "$(hfasked second)" = h-a ] || fail "h-a's failed proof did not send it to the second model alone: $(hfwhy)"
  [ ! -e "$STUB/second-saw-fixer" ] || fail "the file whose proof failed was not put back before the second model read it"
  [ "$(git -C "$R" rev-parse HEAD)" = "$h" ] || fail "the here-document change landed: $(git -C "$R" log --oneline -3)"
  [ "$(hfline h-a '[.proof.pass, (.proof.why | test("code differs")), .result]')" = '[false,true,"open"]' ] && [ "$(heals 'select(.id == "h-a") | .fix.result')" = open ] \
    || fail "h-a's proof is not failed for its code, or h-a is not open with its mark: $(hfwhy)"
}

# Two entries of one file; the fixer changes a line for each, and the judge grades h-b partial (D4). The second model
# changes main's `# adds two` line alone, so it changes nothing in a file not put back, and calls h-b NOTCOMMENT. Bug
# it catches: h-a's part of the fixer's change landed though its file had a partial grade, the file was not put back
# whole (a line of the fixer's landed, or the second model's change found no `# adds two`), an entry of the file did
# not go to the second model, or the fixer's step counted its file as one of its two entries.
t_healsfixpartial() {
  hfsetup
  hfentry h-a cleanup '[P3] src/a.sh:2 the comment says it adds two'
  hfentry h-b cleanup '[P3] src/a.sh:1 the header says nothing'
  hfedit fixer h-a src/a.sh '#!/usr/bin/env bash' '# fixer h-a' 'echo $((1 + 1))'
  hfedit fixer h-b src/a.sh '#!/usr/bin/env bash' '# fixer h-b' '# fixer h-a' 'echo $((1 + 1))'
  printf '%s\n' 'h-a FIXED: done.' 'h-b FIXED: done.' > "$STUB/fixer.answers"; printf '%s\n' 'h-a correct: right.' 'h-b partial: half.' > "$STUB/judge.answers"
  printf '%s\n' 't=$(sed "s/^# adds two\$/# second h-a/" src/a.sh) && printf "%s\n" "$t" > src/a.sh' > "$STUB/second.h-a.sh"
  printf '%s\n' 'h-a FIXED: the comment says one sum.' 'h-b NOTCOMMENT: the header needs code.' > "$STUB/second.answers"
  hfrun
  [ "$(hfasked judge)" = 'h-a h-b' ] && [ "$(hfasked second)" = 'h-a h-b' ] || fail "both entries were not judged and then both sent to the second model: $(hfwhy)"
  [ "$(git -C "$R" show HEAD:src/a.sh)" = "$(printf '%s\n' '#!/usr/bin/env bash' '# second h-a' 'echo $((1 + 1))')" ] && ! git -C "$R" log -p -3 | grep -q 'fixer h-' \
    || fail "main does not hold the second model's change alone on the file put back whole: $(git -C "$R" log -p -2 | head -40)"
  [ "$(jq -c '.steps[0] | [.done, .of]' "$ST/healsfix.json")" = '[2,2]' ] || fail "the fixer's step did not count both entries of its one file done: $(hfwhy)"
  [ "$(heals .id)" = h-b ] && [ "$(hfline h-a '[.result, .judge.grade, .second.verdict]')" = '["fixed","correct","FIXED"]' ] && [ "$(hfline h-b '[.result, .judge.grade]')" = '["open","partial"]' ] \
    || fail "h-a is not fixed by the second model and h-b open: $(hfwhy)"
}

# The fixer calls h-a and h-b STALE (D5); the second model calls h-a STALE and h-b NOTCOMMENT. Bug it catches: the
# fixer's STALE alone dropped an entry, a STALE entry skipped the second model, or the second model's STALE did not drop it.
t_healsfixstale() {
  hfsetup
  hfentry h-a cleanup '[P3] src/a.sh:2 the comment says it adds two'
  hfentry h-b cleanup '[P3] src/b.sh:2 the comment says it adds two'
  printf '%s\n' 'h-a STALE: the file already says it.' 'h-b STALE: the file already says it.' > "$STUB/fixer.answers"
  printf '%s\n' 'h-a STALE: main says it already.' 'h-b NOTCOMMENT: it needs code.' > "$STUB/second.answers"
  hfrun
  [ -z "$(hfasked judge)" ] && [ "$(hfasked second | tr ' ' '\n' | sort | paste -sd' ' -)" = 'h-a h-b' ] || fail "the STALE entries did not go to the second model, or the judge was asked: $(hfwhy)"
  [ "$(jq -c 'select(.id == "h-a") | [.dropped.why, .fix.result, .fix.why]' "$ST/healsdropped.jsonl" 2>&1)" = '["fixed","stale","main says it already."]' ] \
    && [ "$(heals '[.id, .fix.result] | join(":")')" = 'h-b:open' ] || fail "h-a (STALE twice) is not dropped as stale, or h-b (STALE, then NOTCOMMENT) not open: $(cat "$ST/selfheals.jsonl" "$ST/healsdropped.jsonl" 2>&1)"
}

# The fixer calls h-a STALE and the second model calls it FIXED with no edit. Bug it catches (review follow-ups of
# #2973): the line gave the second model a failed proof though no check ran, so the Board's Still open tile said a
# check failed.
t_healsfixnochange() {
  hfsetup
  hfentry h-a cleanup '[P3] src/a.sh:2 the comment says it adds two'
  echo 'h-a STALE: the file already says it.' > "$STUB/fixer.answers"
  echo 'h-a FIXED: the comment is right now.' > "$STUB/second.answers"
  hfrun
  [ "$(hfline h-a '[.result, .second.verdict, .second.proof, (.why | test("changed nothing"))]')" = '["open","FIXED",null,true]' ] \
    && [ "$(heals '[.id, .fix.result] | join(":")')" = 'h-a:open' ] || fail "h-a's line has a proof for a FIXED that changed nothing, or h-a is not open: $(hfwhy)"
}

# The project's checks (test.checkCommand) fail on a comment that says bad (D6). Bug it catches: a file that failed the
# check step landed or was judged, or was not put back for the second model.
t_healsfixcheck() {
  local h
  hfsetup
  tune '.test.checkCommand = "! grep -q bad src/a.sh"'
  hfentry h-a cleanup '[P3] src/a.sh:2 the comment says it adds two'
  hfedit fixer h-a src/a.sh '#!/usr/bin/env bash' '# bad' 'echo $((1 + 1))'
  echo 'h-a FIXED: done.' > "$STUB/fixer.answers"; echo 'h-a NOTCOMMENT: no.' > "$STUB/second.answers"
  printf '%s\n' 'grep -q bad src/a.sh && echo seen >> "$STUB/second-saw-bad"' > "$STUB/second.h-a.sh"
  h=$(git -C "$R" rev-parse HEAD)
  hfrun
  [ "$(git -C "$R" rev-parse HEAD)" = "$h" ] && [ -z "$(hfasked judge)" ] && [ "$(hfasked second)" = h-a ] || fail "the file that failed the checks landed, was judged, or h-a did not go to the second model: $(hfwhy)"
  [ ! -e "$STUB/second-saw-bad" ] || fail "the file that failed the checks was not put back before the second model read it"
  [ "$(hfline h-a '[.proof.pass, (.proof.why | test("checks failed"))]')" = '[false,true]' ] || fail "the run's file does not say h-a's checks failed: $(hfwhy)"
}

# Main changes src/a.sh while the judge reads (D7), so the judge's commit no longer merges; h-b, of src/b.sh, is STALE
# to the fixer and to the second model. Bug it catches: a failed landing dropped h-a, or dropped h-b, an entry of the
# run outside the failed commit, or the record lost the reason.
t_healsfixlandfail() {
  hfsetup
  hfentry h-a cleanup '[P3] src/a.sh:2 the comment says it adds two'
  hfentry h-b cleanup '[P3] src/b.sh:2 the comment says it adds two'
  hfedit fixer h-a src/a.sh '#!/usr/bin/env bash' '# prints two' 'echo $((1 + 1))'
  printf '%s\n' "printf '%s\\n' '#!/usr/bin/env bash' '# moved on main' 'echo \$((1 + 1))' > \"\$R/src/a.sh\" && git -C \"\$R\" commit -qam moved" > "$STUB/judge.h-a.sh"
  printf '%s\n' 'h-a FIXED: done.' 'h-b STALE: already.' > "$STUB/fixer.answers"; echo 'h-a correct: right.' > "$STUB/judge.answers"
  echo 'h-b STALE: main says it already.' > "$STUB/second.answers"
  hfrun
  [ "$(git -C "$R" log -1 --format=%s)" = moved ] || fail "main did not stay at its own move: $(git -C "$R" log --oneline -3)"
  [ "$(heals '[.id, .fix.result] | join(":")' | paste -sd' ' -)" = 'h-a:open h-b:open' ] && [ ! -s "$ST/healsdropped.jsonl" ] \
    || fail "the failed landing dropped h-a or the STALE h-b, or left one with no mark: $(cat "$ST/selfheals.jsonl" "$ST/healsdropped.jsonl" 2>&1)"
  [ "$(jq -c '[.landing[0].landed, (.landing[0].reason | test("does not merge")), .state]' "$ST/healsfix.json")" = '[false,true,"done"]' ] \
    && [ "$(hfline h-a '.why | test("the landing failed: .*does not merge")')" = true ] || fail "the record or the run's file does not hold the landing's reason: $(hfwhy)"
}

# The judge's commit (h-a, src/a.sh) lands; main changes src/b.sh while the second model fixes h-b, so the second
# commit does not merge. Bug it catches: the record's open count left out h-a, kept open with its landed commit as the
# other landing failed, so it said one entry was open where two stay on the list.
t_healsfixlandsecond() {
  hfsetup
  hfentry h-a cleanup '[P3] src/a.sh:2 the comment says it adds two'
  hfentry h-b cleanup '[P3] src/b.sh:2 the comment says it adds two'
  hfedit fixer h-a src/a.sh '#!/usr/bin/env bash' '# prints two' 'echo $((1 + 1))'
  printf '%s\n' 'h-a FIXED: done.' 'h-b STALE: already.' > "$STUB/fixer.answers"; echo 'h-a correct: right.' > "$STUB/judge.answers"
  printf '%s\n' "printf '%s\\n' '#!/usr/bin/env bash' '# second h-b' 'echo \$((1 + 1))' > src/b.sh" \
    "printf '%s\\n' '#!/usr/bin/env bash' '# moved on main' 'echo \$((1 + 1))' > \"\$R/src/b.sh\" && git -C \"\$R\" commit -qam moved" > "$STUB/second.h-b.sh"
  echo 'h-b FIXED: done.' > "$STUB/second.answers"
  hfrun
  [ "$(git -C "$R" show HEAD:src/a.sh | sed -n 2p)" = '# prints two' ] && [ "$(git -C "$R" show HEAD:src/b.sh | sed -n 2p)" = '# moved on main' ] \
    || fail "main does not hold the judge's change and its own move alone: $(git -C "$R" log --oneline -4)"
  [ "$(heals '[.id, .fix.result] | join(":")' | paste -sd' ' -)" = 'h-a:open h-b:open' ] || fail "h-a or h-b left the list: $(cat "$ST/selfheals.jsonl")"
  [ "$(jq -c '[[.landing[] | .landed], .counts.judgeLanded, .counts.open]' "$ST/healsfix.json")" = '[[true,false],1,2]' ] \
    || fail "the record does not count both entries open after the second commit failed: $(hfwhy)"
}

# A stop while the second model reads h-b (D8); h-a passed the judge. Bug it catches: the stop landed nothing, landed
# h-b, dropped h-b, or left the record running.
t_healsfixstop() {
  local evp
  hfsetup
  hfentry h-a cleanup '[P3] src/a.sh:2 the comment says it adds two'
  hfentry h-b cleanup '[P3] src/b.sh:2 the comment says it adds two'
  hfedit fixer h-a src/a.sh '#!/usr/bin/env bash' '# prints two' 'echo $((1 + 1))'
  printf '%s\n' 'h-a FIXED: done.' 'h-b STALE: already.' > "$STUB/fixer.answers"; echo 'h-a correct: right.' > "$STUB/judge.answers"
  hfedit second h-b src/b.sh '#!/usr/bin/env bash' '# second h-b' 'echo $((1 + 1))'; echo 'h-b FIXED: done.' > "$STUB/second.answers"
  mkfifo "$STUB/hold.second" && ev_pipe up && ln -s "$evp" "$STUB/up" || fail "the stub's pipes could not be made"
  loop heals fix > "$T/$CASE/run.out" 2>&1; RC=$?
  [ "$RC" = 0 ] && ev_wait up 120 || fail "heals fix did not reach the second model (exit $RC): $(cat "$T/$CASE/run.out") $(hfwhy)"
  loop heals fix stop > "$T/$CASE/stop.out" 2>&1; RC=$?
  [ "$RC" = 0 ] && [ "$(jq -c '[.state, (.ended | type), has("pid")]' "$ST/healsfix.json")" = '["stopped","string",false]' ] \
    || fail "heals fix stop did not leave the record stopped (exit $RC): $(cat "$T/$CASE/stop.out") $(hfwhy)"
  [ "$(git -C "$R" show HEAD:src/a.sh | sed -n 2p)" = '# prints two' ] && [ "$(git -C "$R" show HEAD:src/b.sh | sed -n 2p)" = '# adds two' ] \
    || fail "the stop did not land h-a's passed file alone: $(git -C "$R" log -p -1 | head -30)"
  [ "$(heals '[.id, .fix.result] | join(":")')" = 'h-b:open' ] && [ "$(jq -r .id "$ST/healsdropped.jsonl")" = h-a ] || fail "the stop did not drop h-a alone and leave h-b open: $(cat "$ST/selfheals.jsonl")"
}

# A stop while the fixer reads h-a, before step 3. Bug it catches: the stop found no list of the judge's passed files,
# so the run ended failed with no line in the run's file and no mark on h-a, or it went on to the judge.
t_healsfixstopfixer() {
  local evp h
  hfsetup
  hfentry h-a cleanup '[P3] src/a.sh:2 the comment says it adds two'
  echo 'h-a FIXED: done.' > "$STUB/fixer.answers"
  mkfifo "$STUB/hold.fixer" && ev_pipe up && ln -s "$evp" "$STUB/up" || fail "the stub's pipes could not be made"
  h=$(git -C "$R" rev-parse HEAD)
  loop heals fix > "$T/$CASE/run.out" 2>&1; RC=$?
  [ "$RC" = 0 ] && ev_wait up 120 || fail "heals fix did not reach the fixer (exit $RC): $(cat "$T/$CASE/run.out") $(hfwhy)"
  loop heals fix stop > "$T/$CASE/stop.out" 2>&1; RC=$?
  [ "$RC" = 0 ] && [ "$(jq -r .state "$ST/healsfix.json")" = stopped ] || fail "a stop in the fixer's step did not leave the record stopped (exit $RC): $(cat "$T/$CASE/stop.out") $(hfwhy)"
  [ "$(git -C "$R" rev-parse HEAD)" = "$h" ] && [ -z "$(hfasked judge)$(hfasked second)" ] || fail "a stop in the fixer's step landed or went on to a later step: $(hfwhy)"
  [ "$(hfline h-a .result)" = '"open"' ] && [ "$(heals '[.id, .fix.result] | join(":")')" = 'h-a:open' ] || fail "h-a has no open line in the run's file or no open mark: $(hfwhy)"
}

# Refused starts (D9): a model outside models.allowed, a check running, a fix running; and land-branch's heals-fix for a
# branch of no running fix. Before them, no entry of the rule open, then 601. Bug it catches: a start went on with a
# model the pack does not allow, beside a running check or fix (two writers of one list), or named the wrong run;
# land-branch skipped the review for any branch; or a run of no entry or of more than 600 started.
t_healsfixrefuse() {
  local fd me
  hfsetup
  hfentry h-y cleanup '[P3] src/a.sh:3 the sum is wrong'
  loop heals fix > "$T/$CASE/run.out" 2>&1; RC=$?
  [ "$RC" = 0 ] && grep -qF 'no comment or doc entry is open; no fix started' "$T/$CASE/run.out" && [ ! -e "$ST/healsfix.json" ] \
    || fail "a start with no comment or doc entry open did not say so and start nothing (exit $RC): $(cat "$T/$CASE/run.out")"
  jq -cn '{id: "h-n", effect: "cleanup", finding: "[P3] src/a.sh:2 the comment says it adds two"} as $e | range(601) | $e | .id = "h-n\(.)"' > "$ST/selfheals.jsonl" 2>/dev/null
  loop heals fix > "$T/$CASE/run.out" 2>&1; RC=$?
  [ "$RC" = 2 ] && grep -qF '601 comment or doc entries are open, over the 600 a run takes' "$T/$CASE/run.out" && [ ! -e "$ST/healsfix.json" ] \
    || fail "a start of 601 entries was not refused (exit $RC): $(cat "$T/$CASE/run.out")"
  : > "$ST/selfheals.jsonl"; hfentry h-a cleanup '[P3] src/a.sh:2 the comment says it adds two'
  tune '.heals.fix.second = "claude-nope-1"'
  loop heals fix > "$T/$CASE/run.out" 2>&1; RC=$?
  [ "$RC" = 2 ] && grep -qF 'heals.fix.second is claude-nope-1, which is not in the pack'"'"'s models.allowed' "$T/$CASE/run.out" && [ ! -e "$ST/healsfix.json" ] \
    || fail "a start with heals.fix.second claude-nope-1 was not refused naming it (exit $RC): $(cat "$T/$CASE/run.out")"
  # A model the pack allows Codex only: each session runs claude, so it is refused too.
  tune 'del(.heals.fix.second) | .models.allowed.codex += ["gpt-6.1-sol"] | .heals.fix.fixer = "gpt-6.1-sol"'
  loop heals fix > "$T/$CASE/run.out" 2>&1; RC=$?
  [ "$RC" = 2 ] && grep -qF 'heals.fix.fixer is gpt-6.1-sol, which is not in the pack'"'"'s models.allowed.claude' "$T/$CASE/run.out" && [ ! -e "$ST/healsfix.json" ] \
    || fail "a start with heals.fix.fixer a Codex model was not refused naming it (exit $RC): $(cat "$T/$CASE/run.out")"
  tune 'del(.heals.fix.fixer)'
  exec {fd}>>"$ST/healscheck.lock" && flock "$fd" || fail "the check's lock could not be taken"
  echo '{"id": "c", "state": "running", "started": "2026-12-05T01:00:00Z"}' > "$ST/healscheck.json"
  loop heals fix > "$T/$CASE/run.out" 2>&1; RC=$?
  [ "$RC" = 2 ] && grep -qF 'a self-heals check is running, started 2026-12-05T01:00:00Z; no fix started' "$T/$CASE/run.out" \
    || { exec {fd}>&-; fail "a start while a check ran was not refused naming the check (exit $RC): $(cat "$T/$CASE/run.out")"; }
  me=$BASHPID # this case's shell: alive, as a running fix's runner is
  jq -cn --argjson p "$me" --arg s "$(p_started "$me")" '{id: "f0f0f0f0f0f0", state: "running", pid: $p, pidStarted: $s, started: "2026-12-05T02:00:00Z"}' > "$ST/healsfix.json"
  loop heals fix > "$T/$CASE/run.out" 2>&1; RC=$?
  exec {fd}>&-
  [ "$RC" = 2 ] && grep -qF 'a self-heals fix is running, started 2026-12-05T02:00:00Z; no fix started' "$T/$CASE/run.out" \
    || fail "a start while a fix ran was not refused naming the fix (exit $RC): $(cat "$T/$CASE/run.out")"
  git -C "$R" branch -q heals-fix/a0a0a0a0a0a0/judge && loop land-branch heals-fix/a0a0a0a0a0a0/judge heals-fix > "$T/$CASE/land.out" 2>&1; RC=$?
  [ "$RC" = 2 ] && grep -qF 'only the running self-heals fix lands its own branch so' "$T/$CASE/land.out" && ! grep -qF heals-fix "$ST/cards.jsonl" 2>/dev/null \
    || fail "land-branch heals-fix of a branch of no running fix was not refused before a card (exit $RC): $(cat "$T/$CASE/land.out")"
}

# The verdict reader (healsfixread()), called alone on one answer. Bug it catches: an uncertain answer (`STALE ?`, a
# sentence of only `?`) was read as a verdict, so a second model's doubt dropped the entry; or a malformed second line
# for an entry (`STALE? maybe`) was cast out before the check for two answers, so the other line stood alone; or a
# question mark inside bold (`STALE: **? I cannot tell**`) or a verdict with no colon (`STALE probably gone`) was read
# as STALE, so the second model's reply dropped the entry; or one behind any other mark (`~~? I cannot tell~~`,
# `(? unsure)`) was. h-i, whose sentence starts with a code span, must keep its verdict and its backticks.
t_healsfixverdicts() {
  local o=$T/$CASE/s
  mkdir -p "$T/$CASE" && printf '{"id":"h-%s"}\n' a b c d e f g h i > "$o.in" \
    && jq -cn --arg r "$(printf '%s\n' 'h-a STALE ? I cannot tell' 'h-b STALE: gone.' 'h-b STALE? maybe' 'h-c FIXED: the comment says so.' 'h-d NOTCOMMENT: ?' \
      'h-e STALE: **? I cannot tell**' 'h-f STALE probably gone' 'h-g STALE: ~~? I cannot tell~~' 'h-h STALE: (? unsure)' 'h-i FIXED: `x` is gone.')" '{result: $r}' > "$o.out" \
    || fail "the answer could not be written"
  ( . "$SRC/lib/healsfix.sh" && healsfixread "$o" "$T/$CASE/v" FIXED STALE NOTCOMMENT ) || fail "healsfixread failed"
  [ "$(jq -c '[.id, .v, .why]' "$T/$CASE/v" | paste -sd' ' -)" = '["h-c","FIXED","the comment says so."] ["h-i","FIXED","`x` is gone."]' ] \
    || fail "the reader did not give h-c's and h-i's verdicts alone: $(cat "$T/$CASE/v")"
}

# A lint finding (the pack's lint finds `lintbad`) on the fixer's change that the judge passed. Bug it catches: the
# landing ran a lint fix session that changed the proved text and still landed it as a GO with no review.
t_healsfixlint() {
  local h
  hfsetup
  tune --arg r "awk '/lintbad/ { print FILENAME \":\" FNR \": lintbad\"; r = 1 } END { exit r }' {files}" '.lint = {commands: [{files: ["*.sh"], run: $r}]}'
  hfentry h-a cleanup '[P3] src/a.sh:2 the comment says it adds two'
  hfedit fixer h-a src/a.sh '#!/usr/bin/env bash' '# prints two lintbad' 'echo $((1 + 1))'
  echo 'h-a FIXED: done.' > "$STUB/fixer.answers"; echo 'h-a correct: right.' > "$STUB/judge.answers"
  h=$(git -C "$R" rev-parse HEAD)
  hfrun
  [ "$(git -C "$R" rev-parse HEAD)" = "$h" ] && [ -z "$(st 'select(.step == "fix") | .card')" ] || fail "the lint finding got a fix session, or the change landed: $(cat "$ST/cards.jsonl") $(hfwhy)"
  [ "$(jq -c '[.landing[0].landed, (.landing[0].reason | test("no fix session may change"))]' "$ST/healsfix.json")" = '[false,true]' ] \
    && [ "$(heals '[.id, .fix.result] | join(":")')" = 'h-a:open' ] || fail "the record does not hold the lint block as the landing's reason, or h-a is not open: $(hfwhy)"
}
