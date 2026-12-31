#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 240
# Engine cases: the planner (`conveyor.sh plan`, lib/planrun.sh): plans kept under the state folder's plans/, each run
# on the CLI, model and effort its start names, read-only, its spend in the planning ledger and held to the plan's cap.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
# The filing's case helpers: pf_bodies (a good plan, mockup and bodies), pf_put and pf_round.
. "$(dirname "${BASH_SOURCE[0]}")/helpers/planfile.sh"
# pl_setup_nohost: a hostless main with no issue and the stand-in for the four CLIs; pl_wait, pl_rec, pl_draft, pl_bare.
. "$(dirname "${BASH_SOURCE[0]}")/helpers/plan.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/revivecase.sh"
# <dest>: build a completed `plan start` checkpoint in an isolated scratch case and save it into <dest>.
pl_make_started() (
  T=${1%/*} CASE=${1##*/}/_build
  export XDG_CONFIG_HOME=$1/_build/config
  unset GH_REPO CONVEYOR_NOW
  pl_setup_nohost
  id=$(loop plan start --cli claude --model claude-sonnet-5-5 --effort high "$STUB/pl-msg") || fail "plan start failed"
  pl_wait "$id" 'done'
  mkdir -p "$1/plans" && chmod 700 "$1/plans" && printf '%s\n' "$id" > "$1/id" \
    && cp -a "$ST/plans/$id" "$1/plans/$id" && rm -rf "$1/plans/$id/lock" "$1/plans/$id/filing" \
    && { [ ! -f "$ST/plans/spend.jsonl" ] || cp -a "$ST/plans/spend.jsonl" "$1/plans/spend.jsonl"; } \
    && rm -rf "$1/_build" || fail "the started plan checkpoint could not be kept"
)
# Hostless setup with a lock-serialized cached `plan start` checkpoint copied into $ST/plans; sets PLID.
pl_started() {
  pl_setup_nohost
  [ -e "$FIXTURE.pl_started" ] || { flock 9 && template pl_started pl_make_started 9>&-; } 9>"$FIXTURE.pl_started.lock" \
    || fail "the started checkpoint could not be made"
  { IFS= read -r PLID < "$FIXTURE.pl_started/id" && [ -n "$PLID" ]; } || fail "the started checkpoint has no plan id"
  rm -rf "$ST/plans" && mkdir -p "$ST/plans" && chmod 700 "$ST/plans" && cp -a "$FIXTURE.pl_started/plans/." "$ST/plans/" \
    || fail "the started checkpoint could not be copied"
}
# <pid> <name>: a process of that name runs under the pid, at any depth.
pl_under() { local c; pgrep -x "$2" -P "$1" > /dev/null && return 0; for c in $(pgrep -P "$1"); do pl_under "$c" "$2" && return 0; done; return 1; }
# <id>: a `plan stop <id>` waits for the runner to end (taend()'s sleep runs under it).
pl_stopwaits() { local p; for p in $(pgrep -f "conveyor.sh plan stop $1"); do pl_under "$p" sleep && return 0; done; return 1; }
# Adding a shot after launch misses the first prompt and fails while the plan is busy.
# Bug it catches (issue 3893): prompt named the state attachment path instead of <wt>.rv/shots/<file>, the copy was
# missing/writable or had wrong bytes, agy's --readonly guard refused reading it, or <wt>.rv stayed after the run.
t_planstartshot() {
  local id path base wt
  pl_setup_nohost
  command -v node >/dev/null || fail "node is needed to run the agy guard hook"
  printf '\211PNG\r\n\032\n' > "$STUB/screen"
  cat > "$STUB/pl-answerer" <<EOF
#!/usr/bin/env bash
cat > "\$STUB/seen-prompt"
base=\$(sed -n 's|^Reference screenshot: .*\.rv/shots/||p' "\$STUB/seen-prompt")
if [ -n "\$base" ] && [ -f "\$PWD.rv/shots/\$base" ] && [[ \$(ls -l "\$PWD.rv/shots/\$base") == -r--* ]]; then
  cp "\$PWD.rv/shots/\$base" "\$STUB/seen-shot"
else
  echo missing > "\$STUB/seen-shot"
fi
jq -cn --arg p "\$PWD.rv/shots/\$base" '{toolCall:{name:"read_file",args:{Path:\$p}}}' \
  | node "$SRC/agy/guard.mjs" --readonly "\$PWD" > "\$STUB/guard-copy" 2>/dev/null
orig=\$(jq -r 'select(.shots) | .shots[0].path' "$ST/plans/"*/plan.json)
jq -cn --arg p "\$orig" '{toolCall:{name:"read_file",args:{Path:\$p}}}' \
  | node "$SRC/agy/guard.mjs" --readonly "\$PWD" > "\$STUB/guard-orig" 2>/dev/null
echo 'ok'
EOF
  chmod +x "$STUB/pl-answerer"
  id=$(loop plan start --shot screen "$STUB/screen" --cli claude --model claude-sonnet-5-5 --effort high - <<< "Explain") || fail "start with screenshot"
  pl_wait "$id" 'done' # Only the background runner delivers the first prompt.
  path=$(pl_rec "$id" '.shots[0].path'); base=${path##*/}; wt=$T/$CASE/cards/plans/$id.1
  [ -f "$path" ] && grep -Fq "Reference screenshot: $wt.rv/shots/$base" "$STUB/pl-prompt" && ! grep -Fq "$path" "$STUB/pl-prompt" \
    || fail "first prompt did not name the copied screenshot: $(cat "$STUB/pl-prompt")"
  cmp "$path" "$STUB/seen-shot" || fail "copied screenshot bytes differed or was not read-only"
  [ "$(cat "$STUB/guard-copy")" = '{"decision":"auto_approve"}' ] || fail "agy --readonly guard refused copied shot: $(cat "$STUB/guard-copy")"
  grep -qF '"decision":"deny"' "$STUB/guard-orig" || fail "agy --readonly guard allowed original state path: $(cat "$STUB/guard-orig")"
  [ ! -e "$wt.rv" ] || fail "the run's .rv folder was left behind"
}
# A stale revision must never edit #42, and a changed gh default must not send the plan elsewhere.
t_planissue() {
  local id rev
  pl_setup_nohost
  echo '{"number":42,"title":"Queue","body":"Keep order"}' > "$STUB/filed"
  touch "$STUB/list-filed" "$STUB/repo-used"
  id=$(loop plan start --issue 42 --cli claude --model claude-sonnet-5-5 --effort high - <<< "Refine") || fail "start #42"
  pl_wait "$id" 'done' # Only the background runner delivers the prompt.
  loop plan update-issue "$id" --rev "$(pl_rec "$id" .planRev)" && fail "overwrote #42 without Markdown"
  jq -e '.issueNum == 42 and .description == "Keep order"' "$ST/plans/$id/plan.json" >/dev/null || fail "lost link"
  loop plan list | jq -e '.[0].issueNum == 42' >/dev/null || fail "link missing from list"
  grep -q '#42' "$STUB/pl-prompt" && grep -q 'Keep order' "$STUB/pl-prompt" || fail "prompt lost #42"
  echo '{"id":"D","title":"Order","chosen":"B","options":[{"id":"A","name":"Last"},{"id":"B","name":"First"}]}' > "$STUB/choice"
  printf '%s\n' "# Queue plan" > "$T/$CASE/plan"
  pf_put --id "$id" decision D "$STUB/choice" decision plan "$T/$CASE/plan"
  rev=$(pl_rec "$id" .planRev)
  loop plan update-issue "$id" --rev "$((rev-1))" && fail "accepted stale revision"
  [ ! -s "$STUB/repo-used" ] || fail "edited before checking revision"
  GH_REPO=other/repo loop plan update-issue "$id" --rev "$rev" || fail "update #42"
  grep -qx 'o/r issue edit' "$STUB/repo-used" && jq -e '.number == 42 and (.body | contains("Order: First") and contains("# Queue plan"))' "$STUB/filed" >/dev/null || fail "wrong edit of #42"
}
# The prompt needs the stored files even after the source changes. Removal must drop both the file and its entry.
t_planshots() {
  local src=$T/$CASE/image png jpg webp shots path
  pl_bare
  printf '\211PNG\r\n\032\n' > "$src"
  png=$(loop plan shots add "$PFID" screen "$src") || fail "PNG refused"
  printf '\377\330\377\340' > "$src"
  jpg=$(loop plan shots add "$PFID" photo "$src") || fail "JPEG refused"
  printf 'RIFF1234WEBP' > "$src"
  webp=$(loop plan shots add "$PFID" page "$src") || fail "WebP refused"
  shots=$(loop plan shots list "$PFID") || fail "shots list failed"
  path=$ST/plans/$PFID/attachments
  jq -e --arg p "$path" --arg a "$png" --arg b "$jpg" --arg c "$webp" '
    map(.id) == [$a,$b,$c] and map(.name) == ["screen","photo","page"] and
    map(.path) == [$p+"/"+$a+".png",$p+"/"+$b+".jpg",$p+"/"+$c+".webp"]' <<<"$shots" >/dev/null || fail "wrong shots: $shots"
  loop plan list | jq -e --argjson shots "$shots" '.[0].shots == $shots' >/dev/null || fail "plan list lost shots"
  cmp "$src" "$path/$webp.webp" && [ -s "$path/$png.png" ] && [ -s "$path/$jpg.jpg" ] || fail "missing screenshot data"
  loop plan shots remove "$PFID" "$jpg" && [ ! -e "$path/$jpg.jpg" ] || fail "JPEG left on disk"
  loop plan shots list "$PFID" | jq -e --argjson shots "$shots" '. == ($shots | del(.[1]))' >/dev/null || fail "wrong shot removed"
  : > "$ST/plans/$PFID/messages.jsonl"
  fx_in ". \"\$HERE/lib/planrun.sh\" && . \"\$HERE/lib/planreview.sh\" && planprompt $PFID '' '' '$T/$CASE/wt'"
  [ "$RC" = 0 ] && grep -Fq "$T/$CASE/wt.rv/shots/$png.png" "$T/$CASE/run.out" && grep -Fq "$T/$CASE/wt.rv/shots/$webp.webp" "$T/$CASE/run.out" \
    && ! grep -Fq "$jpg.jpg" "$T/$CASE/run.out" || fail "prompt lost a screenshot or kept the removed one"
}
# An extension alone must not admit text, an extra byte or a ninth file.
t_planshotlimits() {
  local src=$T/$CASE/image.png i
  pl_bare
  echo text > "$src"
  loop plan shots add "$PFID" fake "$src" && fail "text accepted"
  printf '\211PNG\r\n\032\n' > "$src"
  head -c 5242872 /dev/zero >> "$src"
  loop plan shots add "$PFID" full "$src" || fail "5 MiB refused"
  echo >> "$src"
  loop plan shots add "$PFID" large "$src" && fail "over 5 MiB accepted"
  printf '\211PNG\r\n\032\n' > "$src"
  for i in {2..8}; do loop plan shots add "$PFID" "$i" "$src" || fail "shot $i refused"; done
  loop plan shots add "$PFID" ninth "$src" && fail "ninth shot accepted"
  loop plan shots list "$PFID" | jq -e 'length == 8' >/dev/null || fail "refusal changed the list"
}
# Bug it catches: step ran no next turn or sent the model no talk so far; resume ran again a turn that has its answer;
# planRev went back or stood still; a relative message file was read from main, where conveyor.sh runs, not from the
# folder the command was called in. And (issue 3222): the assistant line of the step's turn and its end event had no
# usd, the amount the ledger has for that run, so the chat could show no cost; plan list gave no title, the first line
# of the first message trimmed to 80 characters with `…`.
t_planstep() {
  local id out rc rev u
  pl_setup_nohost
  { printf 'T%.0s' {1..85}; printf '\nthe rest of the brief\n'; } > "$STUB/pl-msg"
  id=$(loop plan start --cli claude --model claude-sonnet-5-5 --effort high "$STUB/pl-msg") || fail "plan start failed"
  pl_wait "$id" 'done'; rev=$(pl_rec "$id" .planRev)
  out=$(loop plan resume "$id" 2>&1); rc=$?
  [ "$rc" = 2 ] && [[ $out == *"has its answer"* ]] || fail "resume of an answered turn was not refused (exit $rc): $out"
  echo 'and then?' > "$STUB/pl-msg2"
  ( cd "$STUB" && loop plan step "$id" pl-msg2 ) || fail "plan step with a message file relative to its folder failed"
  pl_wait "$id" 'done'
  [ "$(pl_rec "$id" .run)" = 2 ] && [ "$(wc -l < "$ST/plans/$id/messages.jsonl")" = 4 ] || fail "step ran no second turn: $(cat "$ST/plans/$id/messages.jsonl")"
  grep -q 'plan from claude' "$STUB/pl-prompt" && grep -q 'and then?' "$STUB/pl-prompt" || fail "the second run was not sent the talk: $(cat "$STUB/pl-prompt")"
  [ "$(pl_rec "$id" .planRev)" -gt "$rev" ] || fail "planRev did not rise: $rev, then $(pl_rec "$id" .planRev)"
  u=$(jq -s --arg p "$id" 'map(select(.plan == $p and .run == 2)) | if length == 1 and (.[0].usd | type) == "number" and .[0].usd > 0 then .[0].usd else error("no one priced ledger line of run 2") end' "$ST/plans/spend.jsonl") \
    || fail "the ledger has no priced line of run 2: $(cat "$ST/plans/spend.jsonl")"
  jq -se --argjson u "$u" 'map(select(.run == 2 and .role == "assistant")) | length == 1 and .[0].usd == $u' "$ST/plans/$id/messages.jsonl" > /dev/null \
    || fail "the talk's assistant line of run 2 does not have usd $u: $(cat "$ST/plans/$id/messages.jsonl")"
  jq -se --argjson u "$u" 'map(select(.run == 2 and .kind == "end")) | length == 1 and .[0].usd == $u' "$ST/plans/$id/events.jsonl" > /dev/null \
    || fail "the end event of run 2 does not have usd $u: $(cat "$ST/plans/$id/events.jsonl")"
  [ "$(loop plan list | jq -r '.[0].title')" = "$(printf 'T%.0s' {1..79})…" ] || fail "plan list did not give the first line of the first message, trimmed to 80 with ellipsis, as title: $(loop plan list | jq -c '.[0].title')"
}
# Follow-up of 3237 (F2). Bug it catches: a step could name no seat, so the Board's /model on an open Claude plan left
# its next turn on Claude. A step with --cli, --model and --effort runs on that seat, its start event names it, and
# the record keeps it; a step on a seat whose effort codex does not take is refused and keeps the plan's seat (#3917
# removed the allowed-list refusal for unlisted model names).
t_planstepseat() {
  local id out rc
  pl_started; id=$PLID
  # Sharing seat parsing with draft must keep the step form and the rejected arguments.
  out=$(loop plan step "$id" --cli codex --model m --effort "" - 2>&1 <<< "Continue"); rc=$?
  [[ $rc = 2 && $out = *"plan step takes <id> [--cli <cli> --model <model> --effort <effort>] [--rev <planRev>] <message file | ->, not: $id --cli codex --model m --effort  -; nothing started" ]] \
    || fail "step with empty effort (exit $rc): $out"
  out=$(loop plan step "$id" --cli codex --model gpt-6.1-sol --effort huge "$STUB/pl-msg" 2>&1); rc=$?
  [ "$rc" = 2 ] && [[ $out == *"nothing started"* ]] && [ "$(pl_rec "$id" '[.cli, .run] | join(" ")')" = 'claude 1' ] \
    || fail "a step on an effort codex does not take was not refused, or changed the plan (exit $rc): $out; $(pl_rec "$id" .)"
  loop plan step "$id" --cli codex --model gpt-6.1-sol --effort low "$STUB/pl-msg" || fail "plan step with a seat failed"
  pl_wait "$id" 'done'
  [ "$(tail -n 1 "$STUB/pl-args" | cut -d ' ' -f 1)" = codex ] || fail "the step did not run on codex: $(cat "$STUB/pl-args")"
  [ "$(pl_rec "$id" '[.cli, .model, .effort] | join(" ")')" = 'codex gpt-6.1-sol low' ] || fail "the record does not keep the step's seat: $(pl_rec "$id" .)"
  jq -se 'map(select(.run == 2 and .kind == "start")) | length == 1 and .[0].cli == "codex" and .[0].model == "gpt-6.1-sol"' "$ST/plans/$id/events.jsonl" > /dev/null \
    || fail "the start event of run 2 does not name the step's seat: $(cat "$ST/plans/$id/events.jsonl")"
}
# Bug it catches: the Board's /mockup confirmed a planner turn whose answer was never saved, so the plan had no
# mockup (Mockup lab never ticked); a plain turn saved one; or a mockup turn that failed saved one, or its resume saved
# none; or the mockup turn was sent the talk alone, not the decisions saved with `plan artifact`. And: each mockup
# turn saved its whole answer, the sentences around the page too, as the one artifact `mockup`, so the plan had one
# version and Compare no pair; an answer with no page was kept as a mockup; the next turn was not sent the newest
# mockup; the talk held the page.
t_planmockup() {
  local id doc l
  pl_started; id=$PLID
  [ -z "$(ls -A "$ST/plans/$id/artifacts/mockup" 2>/dev/null)" ] || fail "a plain planner turn saved a mockup"
  # A decision saved after the last turn: the mockup turn writes the mockup from the decisions as they are now, so
  # its prompt must hold it. The filing's decision batch is no decision of the plan and is not sent. A mockup saved
  # by hand as `mockup` stays as it is through the next version's save.
  echo 'Use a strict CSP: no inline script.' > "$T/$CASE/dec" && echo '{"issues": []}' > "$T/$CASE/batch" && echo old > "$T/$CASE/old"
  pf_put --id "$id" decision csp "$T/$CASE/dec" decision batch "$T/$CASE/batch"
  doc=$'<!DOCTYPE html>\n<html><body><p>one</p></body></HTML>'
  touch "$STUB/pl-read"
  printf '<!-- From: a.txt -->\n%s\nHere is the page.\n\nTell me what to change.' "$doc" > "$STUB/pl-answer"
  loop plan mockup "$id" "$STUB/pl-msg" || fail "plan mockup failed"
  pl_wait "$id" 'done'
  l=$(loop plan list)
  jq -e '.[0].mockups[0].from == ["a.txt"]' <<<"$l" >/dev/null || fail "the saved page lost its source"
  [[ $(cat "$STUB/pl-prompt") == *'1. Find the page'*'2. Read those files'*'3. Show the page'*'4. Start with one comment <!-- From:'*'5. For a new screen, start from the nearest existing page'*'6. Return one HTML page'*'what next?'* ]] \
    || fail "the engine did not give the six mockup instructions before the message"
  grep -qF 'Use a strict CSP: no inline script.' "$STUB/pl-prompt" && grep -qF '### decision/csp' "$STUB/pl-prompt" \
    || fail "the mockup turn was not sent the decision saved after the last turn: $(cat "$STUB/pl-prompt")"
  ! grep -qF '"issues"' "$STUB/pl-prompt" || fail "the mockup turn was sent the filing's decision batch: $(cat "$STUB/pl-prompt")"
  [ "$(cat "$ST/plans/$id/artifacts/mockup/v1" 2>/dev/null)" = "$doc" ] && [ "$(jq -c '.[0].saved.mockup' <<<"$l")" = true ] \
    || fail "the first mockup turn did not save v1 as its HTML document alone, from the doctype to </html>: $(cat "$ST/plans/$id/artifacts/mockup/v1" 2>&1)"
  [ "$(tail -n 1 "$ST/plans/$id/messages.jsonl" | jq -r .text)" = $'Here is the page.\n\nTell me what to change.\n\n[mockup v1 saved]' ] \
    || fail "the talk line of the mockup turn is not the text after the page, then the saved version: $(tail -n 1 "$ST/plans/$id/messages.jsonl")"
  # Review F2 of issue 3221. Bug it catches: the talk line did not name the version, so the Board took a talk answer
  # that ends with the same line for a mockup turn and showed its saved decisions as code. A talk line names none.
  [ "$(jq -sc 'map(.mockup)' "$ST/plans/$id/messages.jsonl")" = '[null,null,null,"v1"]' ] \
    || fail "only the mockup turn's talk line names its version v1: $(jq -sc 'map(.mockup)' "$ST/plans/$id/messages.jsonl")"
  # Bug it catches: v1 alone, with no older `mockup` beside it, did not tick Mockup lab (saved.mockup checked above).
  pf_put --id "$id" mockup mockup "$T/$CASE/old"
  printf '<!-- From: a.txt -->\n<html><p>two</p></html>\nIs it better?' > "$STUB/pl-answer"
  loop plan mockup "$id" "$STUB/pl-msg" || fail "plan mockup failed"
  pl_wait "$id" 'done'
  [[ $(cat "$STUB/pl-prompt") == *$'## The newest mockup of the plan\n\n### mockup/v1\n\n'"$doc" ]] \
    || fail "the second mockup turn was not sent the newest mockup, v1: $(cat "$STUB/pl-prompt")"
  l=$(loop plan list)
  [ "$(jq -c '.[0].mockups | map(.name) | sort' <<<"$l")" = '["mockup","v1","v2"]' ] && [ "$(cat "$ST/plans/$id/artifacts/mockup/mockup")" = old ] \
    && [ "$(cat "$ST/plans/$id/artifacts/mockup/v2")" = '<html><p>two</p></html>' ] \
    || fail "two mockup turns did not give v1 and v2, each its page alone, beside the old mockup: $(jq -c '.[0].mockups' <<<"$l")"
  # A turn that fails, then a resume whose answer has no page: neither saves a version; the next resume does.
  touch "$STUB/pl-fail"
  loop plan mockup "$id" "$STUB/pl-msg" || fail "plan mockup failed"
  pl_wait "$id" failed
  rm -f "$STUB/pl-fail" && echo 'No page this time.' > "$STUB/pl-answer"
  loop plan resume "$id" || fail "the resume of the mockup turn failed"
  pl_wait "$id" failed
  [ "$(pl_rec "$id" .reason)" = 'the answer has no HTML document' ] && [ "$(loop plan list | jq -c '.[0].mockups | map(.name) | sort')" = '["mockup","v1","v2"]' ] \
    || fail "a mockup answer with no HTML document did not end failed with its reason, or saved a version: $(pl_rec "$id" .reason) $(ls "$ST/plans/$id/artifacts/mockup")"
  echo '<!-- From: a.txt --><html>three</html>' > "$STUB/pl-answer"
  loop plan resume "$id" || fail "the resume of the mockup turn failed"
  pl_wait "$id" 'done'
  [ "$(cat "$ST/plans/$id/artifacts/mockup/v3" 2>/dev/null)" = '<html>three</html>' ] || fail "the resumed mockup turn's page is not v3: $(ls "$ST/plans/$id/artifacts/mockup")"
  # Bug it catches: a mockup turn's answer, a page, was read for decision blocks too and saved one as a decision; and
  # the plan keeps 10 versions: v4 to v10 stored by hand, the 11th turn's save removes v1, the lowest.
  { echo '<!-- From: a.txt --><html>four</html>'; pl_dec mk 2; } > "$STUB/pl-answer" || fail "the answer could not be written"
  pf_put --id "$id" mockup v4 "$STUB/pl-answer" mockup v5 "$STUB/pl-answer" mockup v6 "$STUB/pl-answer" \
    mockup v7 "$STUB/pl-answer" mockup v8 "$STUB/pl-answer" mockup v9 "$STUB/pl-answer" mockup v10 "$STUB/pl-answer"
  loop plan mockup "$id" "$STUB/pl-msg" || fail "plan mockup failed"
  pl_wait "$id" 'done'
  [ ! -e "$ST/plans/$id/artifacts/decision/mk" ] || fail "a mockup turn saved the decision block of its answer"
  [ "$(cat "$ST/plans/$id/artifacts/mockup/v11" 2>/dev/null)" = '<html>four</html>' ] || fail "the 11th mockup turn's page is not v11: $(cat "$ST/plans/$id/artifacts/mockup/v11" 2>&1)"
  [ "$(loop plan list | jq -c '.[0].mockups | map(.name) | sort')" = '["mockup","v10","v11","v2","v3","v4","v5","v6","v7","v8","v9"]' ] \
    || fail "an 11th mockup version did not leave v2 to v11: $(ls "$ST/plans/$id/artifacts/mockup")"
}
# <id> <options>: a decision block of that id with that many options (A, B, ...), as the planner gives one.
pl_dec() {
  printf '```decision\n'
  jq -rn --arg id "$1" --argjson k "$2" '{id: $id, title: "Store", chosen: "A",
    options: ["ABCDEFGH"[:$k] | split("")[] | {id: ., name: "Option \(.)", pros: "p", cons: "c"}]}
    | if $k == 8 then .options[] += {visualHtml: "<b>Store</b>", worksWellWhen: ["local"], watchOutFor: ["locks"]}
        | .options[0].visualHtml += (" " * (65536 - (tojson | utf8bytelength))) else . end | tojson'
  printf '```\n'
}
# pl_talknotes <id>: the text of each note line of the plan's talk, one a line.
pl_talknotes() { jq -r 'select(.role == "note") | .text' "$ST/plans/$1/messages.jsonl"; }
# Issue 3217. Bug it catches: nothing saved the planner's decisions, so the Board's Decisions stage was empty in each
# real plan; a block again of a known id did not replace it, or dropped the owner's chosen; a bad block (not JSON, the
# id batch, past 12 a turn) was saved, failed the turn, or left no note the chat could show after a reload.
t_plandecsave() {
  local id d i
  pl_started; id=$PLID
  { echo 'Two ways to store it:'; pl_dec store 2; } > "$STUB/pl-answer" || fail "the answer could not be written"
  loop plan step "$id" "$STUB/pl-msg" || fail "plan step failed"
  pl_wait "$id" 'done'
  d=$(loop plan list | jq -c '.[0].decisions')
  [ "$(jq -c 'map({id, o: [.options[].id], chosen})' <<<"$d")" = '[{"id":"store","o":["A","B"],"chosen":null}]' ] \
    || fail "the turn's decision block is not the plan's decision, with its options and no chosen of its own: $d"
  jq -c '. + {chosen: "B"}' "$ST/plans/$id/artifacts/decision/store" > "$T/$CASE/chosen" && pf_put --id "$id" decision store "$T/$CASE/chosen"
  # The turn and plan list must both accept all eight visual options at the byte limit and keep the pick, while
  # refusing bad blocks (not JSON, id batch) without failing the turn and noting each reason in the talk.
  { pl_dec store 8; printf '```decision\n{"id": "x", \n```\n'; pl_dec batch 2; } > "$STUB/pl-answer" \
    && loop plan step "$id" "$STUB/pl-msg" || fail "plan step failed"
  pl_wait "$id" 'done'
  d=$(loop plan list | jq -c '.[0].decisions')
  [ "$(jq -c 'map({id, ids: [.options[].id] | join(""), chosen,
      last: (.options[-1] | [.visualHtml, .worksWellWhen, .watchOutFor])})' <<<"$d")" = '[{"id":"store","ids":"ABCDEFGH","chosen":"B","last":["<b>Store</b>",["local"],["locks"]]}]' ] \
    || fail "the block again with 8 visual options did not replace the decision, keeping the owner's chosen B: $d"
  [ "$(ls "$ST/plans/$id/artifacts/decision")" = store ] || fail "a bad block was saved: $(ls "$ST/plans/$id/artifacts/decision")"
  [ "$(pl_talknotes "$id")" = $'decision block 2 not saved: it is not JSON\ndecision block 3 not saved: its id may not be batch' ] \
    || fail "the talk has no note of each block not saved, with its reason: $(cat "$ST/plans/$id/messages.jsonl")"
  for i in $(seq 1 13); do pl_dec "b$i" 2; done > "$STUB/pl-answer" && loop plan step "$id" "$STUB/pl-msg" || fail "plan step failed"
  pl_wait "$id" 'done'
  [ "$(grep -Fxc '[decision store saved]' "$STUB/pl-prompt")" = 2 ] &&
    grep -Fxq 'Two ways to store it:' "$STUB/pl-prompt" && grep -Fq '{"id": "x",' "$STUB/pl-prompt" &&
    [ "$(grep -c '"id":"store"' "$STUB/pl-prompt")" = 1 ] ||
    fail "planner repeated saved decision blocks or lost the current decision, prose or rejected block"
  [ "$(loop plan list | jq -c '.[0].decisionNames | length')" = 13 ] && [ -f "$ST/plans/$id/artifacts/decision/b12" ] \
    && [ ! -e "$ST/plans/$id/artifacts/decision/b13" ] || fail "a turn of 13 blocks did not save the first 12 alone: $(ls "$ST/plans/$id/artifacts/decision")"
  [ "$(pl_talknotes "$id" | tail -n 1)" = 'decision block 13 not saved: a turn saves 12 decision blocks at most' ] \
    || fail "block 13 got no note: $(pl_talknotes "$id")"
  [ "$(jq -sc '[.[] | select(.run == 4 and .kind == "saved")] | length' "$ST/plans/$id/events.jsonl")" = 12 ] \
    || fail "the 12 blocks saved have no saved event each: $(cat "$ST/plans/$id/events.jsonl")"
}
# Bug it catches (review E3 of self-heals entry haf7f9f6346bb): plandecfile() read a saved decision by its form, so
# {"id":"D-01","chosen":"B"}, saved by `plan artifact` under d1 with no title or options, had no id: a turn's valid
# D-01 block made decision/D-01 beside it, without the owner's choice, in place of repairing d1 and keeping chosen B.
t_plandecrepair() {
  local b='```decision' e='```'
  setup '[]'
  { printf '%s\n' "$b"; jq -cn '{id: "D-01", title: "Store", options: [{id: "A", name: "a"}, {id: "B", name: "b"}]}'; printf '%s\n' "$e"; } \
    > "$T/$CASE/answer" || fail "the answer could not be written"
  # shellcheck disable=SC2016 # expanded where fx_in runs it
  fx_in '. "$HERE/lib/issueform.sh" && . "$HERE/lib/planrun.sh" && . "$HERE/lib/planreview.sh" || exit 1
    mkdir -p "$PLANS/p1/artifacts/decision" && : > "$PLANS/p1/messages.jsonl" && echo "{\"id\":\"D-01\",\"chosen\":\"B\"}" > "$PLANS/p1/artifacts/decision/d1" || exit 1
    jq -cn "{id: \"p1\", planRev: 1, cli: \"claude\", model: \"claude-sonnet-5-5\", effort: \"high\", planusd: 5, state: \"running\", run: 1, created: \"2026-01-01T00:00:00Z\"}" \
      > "$PLANS/p1/plan.json" || exit 1
    plandecsave p1 1 "$(<"$T/$CASE/answer")"; echo "rc=$?"
    ls "$PLANS/p1/artifacts/decision"
    jq -c "{id, n: (.options | length), chosen}" "$PLANS/p1/artifacts/decision/d1"'
  [ "$(cat "$T/$CASE/run.out")" = 'rc=0
d1
{"id":"D-01","n":2,"chosen":"B"}' ] \
    || fail "plandecsave of D-01 did not repair d1, saved with fields missing, keeping chosen B: $(cat "$T/$CASE/run.out")"
}
# Issue 3218. Bug it catches: no command stored the owner's pick, so a reload lost it and the planner read none; the
# Decisions tick was true while a decision had no choice; a pick of an option or a decision the plan does not have, at
# an old planRev, or while a turn runs (its end saves decisions too) changed the plan. The plan is written by hand, in
# the state each step needs: no turn is run.
t_planpick() {
  local id d l out rc a rev
  pl_bare; id=$PFID
  for d in D-01 D-02; do
    printf '{"id":"%s","title":"Store","options":[{"id":"A","name":"Files"},{"id":"B","name":"SQLite"}]}\n' "$d" > "$T/$CASE/$d" || fail "the decision $d could not be written"
  done
  pf_put --id "$id" decision D-01 "$T/$CASE/D-01" decision D-02 "$T/$CASE/D-02"
  loop plan pick "$id" D-01 B > "$T/$CASE/out" 2>&1 || fail "plan pick D-01 B failed: $(cat "$T/$CASE/out")"
  l=$(loop plan list)
  [ "$(jq -c '.[0] | [(.decisions | map(.chosen)), .saved.decision]' <<<"$l")" = '[["B",null],false]' ] \
    || fail "the pick was not stored as D-01's chosen B, or the tick was true with D-02 not chosen: $l"
  rev=$(pl_rec "$id" .planRev)
  for a in 'D-01 E' 'D-09 A' 'D-02 A --rev 0'; do
    # shellcheck disable=SC2086 # each word of $a is one argument of the pick
    out=$(loop plan pick "$id" $a 2>&1); rc=$?
    [ "$rc" = 2 ] && [[ $out == *"nothing changed"* ]] && [ "$(pl_rec "$id" .planRev)" = "$rev" ] || fail "plan pick $id $a was not refused, or changed the plan (exit $rc): $out"
  done
  [ "$(loop plan list)" = "$l" ] || fail "a refused pick changed plan list"
  jq -c '.state = "running"' "$ST/plans/$id/plan.json" > "$T/$CASE/run.json" && cp "$T/$CASE/run.json" "$ST/plans/$id/plan.json" || fail "the plan could not be set running"
  l=$(loop plan list)
  out=$(loop plan pick "$id" D-02 A 2>&1); rc=$?
  [ "$rc" = 2 ] && [[ $out == *"a turn is running: pick again when it ends"* ]] && [ "$(loop plan list)" = "$l" ] \
    || fail "a pick while a turn runs was not refused, or changed the plan (exit $rc): $out"
  jq -c '.state = "done"' "$ST/plans/$id/plan.json" > "$T/$CASE/run.json" && cp "$T/$CASE/run.json" "$ST/plans/$id/plan.json" || fail "the plan could not be set done"
  loop plan pick "$id" D-02 A --rev "$(pl_rec "$id" .planRev)" > /dev/null || fail "plan pick D-02 A at the plan's planRev failed"
  [ "$(loop plan list | jq -c '.[0].saved.decision')" = true ] || fail "the tick was not true with each decision chosen: $(loop plan list)"
  loop plan pick "$id" D-01 none > /dev/null || fail "plan pick D-01 none failed"
  [ "$(loop plan list | jq -c '.[0] | [(.decisions | map(.chosen)), .saved.decision]')" = '[[null,"A"],false]' ] \
    || fail "none did not take D-01's choice away: $(loop plan list)"
}
# Issue 3219. Bug it catches: no turn wrote the plan's batch, so the filing had none in each real run (only `plan
# artifact` wrote it); a draft with a decision not chosen ran; a batch the filing refuses (no issues) was saved, or its
# plan was; a review started on a batch drafted before the owner picked another option. The draft's runs are real
# runs, waited on in the record (pl_wait): the save is the runner's end of the run (planfinish()).
t_plandraft() {
  local id out rc n
  pl_started; pf_bodies; id=$PLID
  printf '%s\n' '{"id":"D-01","title":"Store","options":[{"id":"A","name":"Files"},{"id":"B","name":"SQLite"}]}' > "$T/$CASE/d" \
    && pf_put --id "$id" decision D-01 "$T/$CASE/d" mockup v1 "$T/$CASE/ui.html"
  out=$(loop plan draft "$id" 2>&1); rc=$?
  [ "$rc" = 2 ] && [[ $out == *"each decision needs a choice first"* ]] && [ "$(pl_rec "$id" .run)" = 1 ] \
    || fail "a draft on a plan whose decision has no choice was not refused, or ran (exit $rc): $out"
  loop plan pick "$id" D-01 A > /dev/null || fail "plan pick D-01 A failed"
  pl_draft '[]'
  loop plan draft "$id" || fail "plan draft failed"
  pl_wait "$id" failed
  grep -qF 'Write the plan and its issues from the decisions as chosen and the newest mockup.' "$STUB/pl-prompt" \
    || fail "the draft turn was not sent the draft's message: $(cat "$STUB/pl-prompt")"
  # Bug it catches: the draft asked for mockup ranges as M<a>-M<b>, which the filing's reader (mockupranges()) refuses.
  # The form the prompt sent asks for, filled in as lines 1 to 5, must be read by that reader as 1 to 5.
  n=$(grep -m 1 -oE 'gives the line ranges as [^ ]+\.' "$STUB/pl-prompt") n=${n#gives the line ranges as } n=${n%.}
  n=${n//<a>/1} n=${n//<b>/5}
  out=$( (. "$SRC/lib/issueform.sh" && mockupranges draft 9 "Mockup lines: $n") 2>&1) \
    && [ "$out" = '1 5' ] || fail "the draft prompt asked for mockup ranges as \"$n\" for lines 1 to 5, which filing does not read as 1 to 5: $out"
  [[ $(pl_rec "$id" .reason) == 'the batch of the draft is not one JSON object '*' with 1 to 40 issues' ]] \
    && [ ! -e "$ST/plans/$id/artifacts/decision/batch" ] && [ ! -e "$ST/plans/$id/artifacts/decision/plan" ] \
    || fail "a draft with no issues did not fail with the filing reader's reason, or saved its batch or plan: $(pl_rec "$id" .reason); $(ls "$ST/plans/$id/artifacts/decision")"
  # The resume of the failed draft is a draft turn too. The decision block and the page of its answer are not saved.
  pl_draft "$(jq -cn --arg a "$PFB1" --arg b "$PFB2" --arg c "$PFB3" '[{title: "Plan stepper", body: $a}, {title: "Plan batch store", body: $b}, {title: "Start button", body: $c}]')"
  { pl_dec mk 2; echo '<html>a page</html>'; } >> "$STUB/pl-answer" || fail "the answer could not be written"
  loop plan resume "$id" || fail "the resume of the draft failed"
  pl_wait "$id" 'done'
  [ "$(jq -c '[.plan, .mockup, (.issues | length)]' "$ST/plans/$id/artifacts/decision/batch" 2>&1)" = '["plan","v1",3]' ] \
    && cmp -s "$T/$CASE/plan.md" "$ST/plans/$id/artifacts/decision/plan" \
    || fail "the draft did not save its plan block as decision/plan and its 3 issues as decision/batch of the newest mockup: $(cat "$ST/plans/$id/artifacts/decision/batch" 2>&1)"
  [ "$(loop plan list | jq -c '.[0] | [.batchFresh, .decisionNames, (.mockups | map(.name))]')" = '[true,["D-01"],["v1"]]' ] \
    || fail "after the draft the list did not give batchFresh true, with plan no decision and no mockup saved: $(loop plan list | jq -c '.[0] | [.batchFresh, .decisionNames, .mockups]')"
  PFID=$id pf_round '[]'
  loop plan preflight "$id" > "$T/$CASE/out" 2>&1 && grep -qF "plan $id passes each check of its filing" "$T/$CASE/out" \
    || fail "the filing's preflight did not take the drafted batch of 3 issues: $(cat "$T/$CASE/out")"
  loop plan pick "$id" D-01 B > /dev/null || fail "plan pick D-01 B failed"
  [ "$(loop plan list | jq -c '.[0].batchFresh')" = false ] || fail "a pick after the draft left batchFresh true"
  n=$(wc -l < "$STUB/pl-args")
  out=$(loop plan review "$id" --seat claude,claude-sonnet-5-5,high,arch 2>&1); rc=$?
  [ "$rc" = 2 ] && [[ $out == *"the plan has no draft of its issues for the decisions, mockups and spec as they are: run plan draft $id"* ]] \
    && [ ! -e "$ST/plans/$id/reviews/2" ] && [ "$(wc -l < "$STUB/pl-args")" = "$n" ] \
    || fail "plan review on a stale batch was not refused with the text that names plan draft, or started a round (exit $rc): $out"
}
# Bug it catches: a run that spent past its plan's --usd cap went on running (here it would hold until stopped), or
# the plan could run again, so planning spend had no bound.
t_planbudget() {
  local id out rc a b
  pl_setup_nohost
  echo 1000000 > "$STUB/pl-tokens"; touch "$STUB/pl-spend" "$STUB/pl-hold"
  id=$(loop plan start --cli claude --model claude-sonnet-5-5 --effort high --usd 0.5 "$STUB/pl-msg") || fail "plan start failed"
  pl_wait "$id" stopped
  [[ $(pl_rec "$id" .reason) == *"reached the plan's cap"* ]] || fail "the run was not ended at the cap: $(pl_rec "$id" .)"
  read -r a b < "$STUB/pl-tree" && ! kill -0 "$a" 2>/dev/null && ! kill -0 "$b" 2>/dev/null || fail "the CLI ($a) or its child ($b) runs on past the cap"
  jq -e --arg p "$id" 'select(.plan == $p) | .usd > 0.5' "$ST/plans/spend.jsonl" > /dev/null || fail "the run's spend is not in the ledger: $(cat "$ST/plans/spend.jsonl")"
  rm -f "$STUB/pl-hold"
  out=$(loop plan resume "$id" 2>&1); rc=$?
  [ "$rc" = 2 ] && [[ $out == *"of its cap of \$0.5"* ]] || fail "a resume past the cap was not refused (exit $rc): $out"
  [ "$(wc -l < "$STUB/pl-args")" = 1 ] && [ "$(wc -l < "$ST/plans/$id/messages.jsonl")" = 1 ] || fail "a run past the cap started, or an answer was kept"
}
# Self-heals entry hcf8ad1966c2f. Bug it catches: a Codex run that spent past its cap during its turn went on (here it
# would hold until stopped): its output gives usage only at turn.completed, and the running total Codex writes to its
# session file meanwhile was never read.
t_plancodexcap() {
  local id a b
  pl_setup_nohost
  # Codex's home of the case's own: the shared one is read-only (lib.sh), and this one gets a session file.
  export CODEX_HOME=$T/$CASE/codex-home; mkdir -p "$CODEX_HOME" || fail "the case's Codex home could not be made"
  echo 1000000 > "$STUB/pl-tokens"; touch "$STUB/pl-cxlive" "$STUB/pl-hold"
  id=$(loop plan start --cli codex --model gpt-6.1-sol --effort low --usd 0.5 "$STUB/pl-msg") || fail "plan start failed"
  pl_wait "$id" stopped
  [[ $(pl_rec "$id" .reason) == *"reached the plan's cap"* ]] || fail "the Codex run was not ended at the cap: $(pl_rec "$id" .)"
  read -r a b < "$STUB/pl-tree" && ! kill -0 "$a" 2>/dev/null && ! kill -0 "$b" 2>/dev/null || fail "the CLI ($a) or its child ($b) runs on past the cap"
}
# Self-heals entry h142a7fa47149. Bug it catches: with the project's builder and reviewer on Codex and one issue's
# builder on Claude (`control card`), a Claude plan ran on the default login, which the guard reads for that issue's
# card (cardheld(), lib/pick.sh), so planning could spend its quota and hold the card.
t_plancardacct() {
  local id
  pl_setup_nohost
  loop control model codex gpt-6.1-sol low > /dev/null && loop control reviewer codex gpt-6.1-sol low > /dev/null \
    && loop control card 5 builder claude-sonnet-5-5 high > /dev/null || fail "the seats could not be set"
  mkdir -p "$XDG_CONFIG_HOME/conveyor" && jq -cn --arg a "$T/$CASE/plan-acct" '{accounts: [{name: "plan-acct", configDir: $a}]}' \
    > "$XDG_CONFIG_HOME/conveyor/host.json" || fail "the host file could not be written"
  id=$(loop plan start --cli claude --model claude-sonnet-5-5 --effort high "$STUB/pl-msg") || fail "plan start failed"
  pl_wait "$id" 'done'
  [ "$(cat "$STUB/pl-env")" = "$T/$CASE/plan-acct" ] || fail "the Claude plan did not run on the account no card uses: $(cat "$STUB/pl-env")"
}
# Self-heals entry h1c90c1ed1371. Bug it catches: the plans folder took the checkout's umask 0002 (mode 775, and an
# older folder kept it), so another user of the host read the talks and one of the group could change plan.json and
# spend.jsonl.
t_planprivate() {
  local id
  pl_setup_nohost
  mkdir -p "$ST/plans" && chmod 775 "$ST/plans" || fail "the older plans folder could not be made"
  id=$(umask 0002 && loop plan start --cli claude --model claude-sonnet-5-5 --effort high "$STUB/pl-msg") || fail "plan start failed"
  pl_wait "$id" 'done'
  [ "$(p_owner "$ST/plans" | cut -d ' ' -f 3)" = 700 ] || fail "the plans folder is open to others: $(p_owner "$ST/plans")"
}
# Self-heals entry h5e2ca38e0cd3. Bug it catches: a message or an answer over 128 KiB (a mockup page) went to jq as one
# argument, which Linux refuses, so the mockup was never kept and the run stayed running. BASH_ENV is empty so the
# engine runs the jq program, not the runner's built-in (tools/sh-accel/load.sh), which takes an argument of any size.
t_planbig() {
  local id
  pl_started; id=$PLID
  touch "$STUB/pl-read"
  { printf '<!-- From: a.txt --><html>'; head -c 140000 /dev/zero | tr '\0' a; printf '</html>A page.'; } > "$STUB/pl-answer" && head -c 140000 /dev/zero | tr '\0' m > "$STUB/pl-big" || fail "the large texts could not be made"
  BASH_ENV='' loop plan mockup "$id" "$STUB/pl-big" || fail "plan mockup with a message of 140000 bytes failed"
  pl_wait "$id" 'done'
  [ "$(cat "$ST/plans/$id/artifacts/mockup/v1" 2>/dev/null)" = "$(sed 's/^.*-->//;s/A page\.$//' "$STUB/pl-answer")" ] || fail "the 140000-byte page was not kept as the mockup v1"
  [ "$(jq -sc 'map(.text) | .[2:] | [(.[0] | length), .[1]]' "$ST/plans/$id/messages.jsonl")" = '[140000,"A page.\n\n[mockup v1 saved]"]' ] \
    || fail "the large message and the answer outside the page are not in the talk: $(jq -sc 'map(.text | length)' "$ST/plans/$id/messages.jsonl")"
  # A newest mockup of exactly the 300,000 bytes a prompt gives whole goes in the next prompt whole: bug it catches,
  # the newline the save adds after the page was counted, so this page was called too large.
  head -c 300000 /dev/zero | tr '\0' b > "$T/$CASE/huge" && loop plan artifact "$id" mockup v2 "$T/$CASE/huge" > /dev/null || fail "mockup v2 could not be stored"
  BASH_ENV='' loop plan step "$id" "$STUB/pl-msg" || fail "plan step failed"
  pl_wait "$id" 'done'
  [[ $(cat "$STUB/pl-prompt") == *$'### mockup/v2\n\n'"$(<"$T/$CASE/huge")" ]] \
    || fail "the next prompt did not give the newest mockup of 300000 bytes whole: $(tail -c 300 "$STUB/pl-prompt")"
  # One byte over is named in the next prompt by one line, not sent: bug it catches, a page of any size sent with each turn.
  printf b >> "$T/$CASE/huge" && loop plan artifact "$id" mockup v3 "$T/$CASE/huge" > /dev/null || fail "mockup v3 could not be stored"
  BASH_ENV='' loop plan step "$id" "$STUB/pl-msg" || fail "plan step failed"
  pl_wait "$id" 'done'
  [[ $(cat "$STUB/pl-prompt") == *$'### mockup/v3\n\nIt is 300001 bytes, over the 300000 a prompt gives: too large to give.' ]] && ! grep -q bbbb "$STUB/pl-prompt" \
    || fail "the next prompt did not name the too large newest mockup in one line: $(tail -c 300 "$STUB/pl-prompt")"
}
# Bug it catches: plan stop left the run's CLI or a child of it running, or took away the plan's earlier files; a
# stopped turn could not be run again.
t_planstop() {
  local id a b out1
  pl_started; id=$PLID
  out1=$(cat "$ST/plans/$id/runs/1.out")
  touch "$STUB/pl-hold"
  loop plan step "$id" - < "$STUB/pl-msg" || fail "plan step with the message on stdin failed"
  wait_until "[ -s '$STUB/pl-tree' ]" || fail "the held run never started"
  read -r a b < "$STUB/pl-tree"
  # Bug it catches: a stop confirmed for run 1 (the Board's Stop beside run 1's answer) stopped run 2, which started
  # since: a stop that names a run stops only that run.
  out1=$(loop plan stop "$id" 1 2>&1) && fail "a stop of run 1 was not refused while run 2 runs: $out1"
  [[ $out1 == *"run 1 is not the live run of plan $id (run 2 is); nothing stopped"* ]] && kill -0 "$a" && [ "$(pl_rec "$id" .state)" = running ] \
    || fail "a stop of run 1 stopped run 2, or did not say why it stopped nothing: $out1"
  out1=$(cat "$ST/plans/$id/runs/1.out")
  loop plan stop "$id" 2 > /dev/null || fail "plan stop failed"
  ! kill -0 "$a" 2>/dev/null && ! kill -0 "$b" 2>/dev/null || fail "the stopped run's CLI ($a) or its child ($b) still runs"
  [ "$(pl_rec "$id" '"\(.state) \(.run) \(.pid)"')" = 'stopped 2 null' ] || fail "the plan is not stopped: $(pl_rec "$id" .)"
  [ "$(cat "$ST/plans/$id/runs/1.out")" = "$out1" ] && [ "$(jq -sc 'map(.role)' "$ST/plans/$id/messages.jsonl")" = '["user","assistant","user"]' ] \
    || fail "the earlier run's files or the talk changed: $(cat "$ST/plans/$id/messages.jsonl")"
  [ "$(tail -n 1 "$ST/plans/$id/events.jsonl" | jq -r '"\(.run) \(.kind) \(.state)"')" = '2 end stopped' ] || fail "no end event for the stopped run"
  [ ! -e "$T/$CASE/cards/plans/$id.2" ] || fail "the stopped run's worktree was left"
  rm -f "$STUB/pl-hold"
  loop plan resume "$id" || fail "resume of the stopped turn failed"
  pl_wait "$id" 'done'
  [ "$(jq -sc 'map(.role)' "$ST/plans/$id/messages.jsonl")" = '["user","assistant","user","assistant"]' ] || fail "resume did not answer the stopped turn"
}
# Bug it catches: plan stop printed that it stopped a run whose CLI had ended before the stop reached it, while the
# runner, which no longer takes a TERM then, recorded the run done. The case holds the plans' index lock so the
# runner waits at it past that point; the stop is let go on once it has sent its TERM and waits for the runner.
t_planstopdone() {
  local id fd sp g
  pl_setup_nohost
  mkfifo "$STUB/pl-gate" || fail "the gate could not be made"
  id=$(loop plan start --cli claude --model claude-sonnet-5-5 --effort high "$STUB/pl-msg") || fail "plan start failed"
  # The open blocks until the run's CLI opens the gate. The runner takes the plans' index lock for its grounding
  # writes before it starts the CLI (planrun()), so the case takes that lock only once the CLI waits at the gate. Bug
  # of the case: it took the lock first, and the runner then never started the CLI. A CLI that never comes is ended
  # by the file's timeout.
  exec {g}> "$STUB/pl-gate"
  exec {fd}>>"$ST/plans/index.lock" && flock "$fd" || fail "the plans' index lock could not be taken"
  echo go >&"$g"; exec {g}>&-
  wait_until "rv_lockwaits $(pl_rec "$id" .pid)" || fail "the runner never came to the plans' lock"
  loop plan stop "$id" > "$T/$CASE/stop" 2>&1 {fd}>&- & sp=$! # the lock's descriptor closed: a copy of it holds the lock
  # The stop's process is found by its command line: the case runner may start it in its zygote, not under $sp.
  wait_until "pl_stopwaits $id" || fail "plan stop never came to wait for the runner"
  exec {fd}>&-
  wait "$sp" || fail "plan stop failed: $(cat "$T/$CASE/stop")"
  [ "$(pl_rec "$id" .state)" = 'done' ] || fail "the run the CLI had ended is not recorded done: $(pl_rec "$id" .)"
  grep -q 'run 1 ended done before the stop reached it' "$T/$CASE/stop" || fail "plan stop did not say the run had ended done: $(cat "$T/$CASE/stop")"
}
# Bug it catches: a Stop or a resume confirmed on the Board at one planRev acted on the plan after a run started since
# (the Board's Stop of run 1 stopped run 2): with --rev, plan stop and plan resume refuse a plan at another planRev.
t_planrev() {
  local id rev out rc
  pl_setup_nohost
  touch "$STUB/pl-hold"
  id=$(loop plan start --cli claude --model claude-sonnet-5-5 --effort high "$STUB/pl-msg") || fail "plan start failed"
  wait_until "[ -s '$STUB/pl-tree' ]" || fail "the held run never started"
  rev=$(pl_rec "$id" .planRev)
  out=$(loop plan stop "$id" --rev $((rev - 1)) 2>&1); rc=$?
  [ "$rc" = 2 ] && [[ $out == *"changed since it was read"* ]] || fail "a stop at an older planRev was not refused (exit $rc): $out"
  [ "$(pl_rec "$id" .state)" = running ] || fail "a stop at an older planRev stopped the run: $(pl_rec "$id" .)"
  # The Board's form: the planRev and the run its bar named (dashboard_server_plans.py's plan_script()).
  loop plan stop "$id" --rev "$rev" 1 > /dev/null || fail "plan stop of run 1 at the plan's planRev failed"
  [ "$(pl_rec "$id" '"\(.state) \(.run)"')" = 'stopped 1' ] || fail "the plan is not stopped: $(pl_rec "$id" .)"
  rev=$(pl_rec "$id" .planRev)
  out=$(loop plan resume "$id" --rev $((rev - 1)) 2>&1); rc=$?
  [ "$rc" = 2 ] && [[ $out == *"changed since it was read"* ]] || fail "a resume at an older planRev was not refused (exit $rc): $out"
  [ "$(pl_rec "$id" '"\(.state) \(.run)"')" = 'stopped 1' ] || fail "a refused resume ran the turn: $(pl_rec "$id" .)"
  out=$(loop plan stop "$id" --rev x 2>&1); rc=$?
  [ "$rc" = 2 ] && [[ $out == *"takes <id> [--rev <planRev>]"* ]] || fail "a --rev that is no number was not refused (exit $rc): $out"
}
# Bug it catches: a planning run that failed wrote its error or spend into the belt's state (its records, control
# record or limit marks), where it could hold back the cards.
t_planerror() {
  local id before
  pl_setup_nohost
  touch "$STUB/pl-fail"
  before=$(cd "$ST" && find . -path ./plans -prune -o -type f -print0 | sort -z | xargs -0 md5sum)
  id=$(loop plan start --cli claude --model claude-sonnet-5-5 --effort high "$STUB/pl-msg") || fail "plan start failed"
  pl_wait "$id" failed
  [[ $(pl_rec "$id" .reason) == "exit 1: the model service is down" ]] || fail "the error is not in the plan's record: $(pl_rec "$id" .reason)"
  [ "$(jq -r .usd "$ST/plans/spend.jsonl")" = 0 ] || fail "a run that printed nothing was not priced at 0: $(cat "$ST/plans/spend.jsonl")"
  [ "$(cd "$ST" && find . -path ./plans -prune -o -type f -print0 | sort -z | xargs -0 md5sum)" = "$before" ] \
    || fail "a planning run changed the belt's state: $(diff <(echo "$before") <(cd "$ST" && find . -path ./plans -prune -o -type f -print0 | sort -z | xargs -0 md5sum))"
}
# Issue 3663. Bug it catches: PLANASK (planprompt()) or plan-issue-form.md (plandraftmsg()) dropped the SSOT guidance
# requiring ## Design to name existing helpers/sources by separate file path and function() references (or describe the
# unsuccessful search).
t_planssot() {
  local p=$T/$CASE/prompt d=$T/$CASE/draft prompt body
  pl_bare
  : > "$ST/plans/$PFID/messages.jsonl"
  # shellcheck disable=SC2016 # expanded where fx_in runs it
  fx_in '. "$HERE/lib/planrun.sh" && . "$HERE/lib/planreview.sh" || exit 1
    planprompt "'"$PFID"'" "" "" "'"$T/$CASE/wt"'" > "'"$p"'" && plandraftmsg > "'"$d"'"'
  [ "$RC" = 0 ] || fail "planprompt or plandraftmsg failed (exit $RC): $(cat "$T/$CASE/run.out")"
  prompt=$(<"$p")
  [[ $prompt == *'single sources of truth rather than parallel implementations'*'separate file path and function() references in ## Design'*'unsuccessful search'* ]] \
    || fail "planprompt (PLANASK) missed SSOT grounding or separate file path / function() guidance: $(head -n 5 "$p")"
  # Bug it catches (#4038): PLANASK dropped the no-silent-fallback rule or failure-display requirement for ## Design.
  [[ $prompt == *'Plan no fallback that hides a failure. For each source that a task reads, say in ## Design what the user sees when it fails.'* ]] \
    || fail "planprompt (PLANASK) missed the fallback rule: $(head -n 5 "$p")"
  body=$(sed -n '/^## Each issue body$/,/^## The items of the plan$/p' "$d")
  [[ $body == *'## Design'*'existing helpers, modules, or data sources'*'separate file path and `function()` references'*'unsuccessful search'* ]] \
    || fail "plandraftmsg (plan-issue-form.md) missed ## Design SSOT grounding under ## Each issue body: $body"
}
