#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 240
# Engine cases: the planner (`conveyor.sh plan`, lib/planrun.sh): plans kept under the state folder's plans/, each run
# on the CLI, model and effort its start names, read-only, its spend in the planning ledger and held to the plan's cap.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
# pl_setup: a main with no issue and the stand-in for the four CLIs.
. "$(dirname "${BASH_SOURCE[0]}")/helpers/plan.sh"
# <cli> <model> <effort> <text the argument line must hold>...: a plan started on them runs that CLI once, with the
# model, effort and read-only flags asked, in a detached worktree of main it cannot write, which is gone at its end;
# its answer is the talk's second message, and the events say start, text, end.
pl_launch() {
  local id out x
  pl_setup
  if [ "$1" = opencode ]; then
    # A runner forked before start can emit text first. A shell variable records what it inherited regardless of scheduling.
    # shellcheck disable=SC2016 # expanded in fx_in
    fx_in '. "$HERE/lib/planrun.sh" && . "$HERE/lib/planreview.sh" || exit 9
      eval "pl_$(declare -f planevent)"
      eval "pl_$(declare -f planrun)"
      planevent() { pl_planevent "$@" && pl_event=$2; }
      planrun() { echo "${pl_event:-}" > "$STUB/at-fork"; pl_planrun "$@"; }
      plancmd start --cli '"$1"' --model '"$2"' --effort '"$3"' "$STUB/pl-msg"'
    id=$(cat "$T/$CASE/run.out")
    [ "$RC" = 0 ] || fail "plan start on $1 failed: $id"
  else
    id=$(loop plan start --cli "$1" --model "$2" --effort "$3" "$STUB/pl-msg" 2> "$T/$CASE/err") || fail "plan start on $1 failed: $(cat "$T/$CASE/err")"
  fi
  pl_wait "$id" 'done'
  out=$(cat "$STUB/pl-args")
  [ "$(wc -l < "$STUB/pl-args")" = 1 ] && [[ $out == "${1/antigravity/agy} "* ]] || fail "the $1 CLI did not run once: $out"
  for x in "${@:4}"; do [[ $out == *"$x"* ]] || fail "the $1 run did not get the seat asked ($x): $out"; done
  # One line of arguments alone: the stand-in adds a second when it could write in its folder.
  [ "$(cat "$STUB/pl-dirs")" = "$T/$CASE/cards/plans/$id.1" ] || fail "the run was not in the plan's worktree: $(cat "$STUB/pl-dirs")"
  [ ! -e "$T/$CASE/cards/plans/$id.1" ] || fail "the run's worktree was left"
  [ "$(jq -sc 'map([.role, .text])' "$ST/plans/$id/messages.jsonl")" = "[[\"user\",\"what next?\"],[\"assistant\",\"plan from ${1/antigravity/agy}\"]]" ] \
    || fail "the talk does not hold the message and the $1 answer: $(cat "$ST/plans/$id/messages.jsonl")"
  [ "$(jq -sc 'map(.kind)' "$ST/plans/$id/events.jsonl")" = '["start","text","end"]' ] || fail "the events are not start, text, end: $(cat "$ST/plans/$id/events.jsonl")"
  [ "$(jq -r '"\(.plan) \(.cli) \(.usd != null)"' "$ST/plans/spend.jsonl")" = "$id $1 true" ] || fail "the run's spend is not in the planning ledger: $(cat "$ST/plans/spend.jsonl")"
}

# A failed publisher left a paid worker that could claim the same run number on resume.
t_planpublishretry() {
  local id
  pl_setup
  # Hold both real runners at entry so the orphan checks the record while the retry owns run 1.
  # shellcheck disable=SC2016 # expanded in fx_in
  fx_in '. "$HERE/lib/planrun.sh" && . "$HERE/lib/planreview.sh" || exit 1
    mkfifo "$STUB"/{old,new,end} && exec {old}<>"$STUB/old" {new}<>"$STUB/new" {end}<>"$STUB/end" || exit 2
    eval "pl_$(declare -f planrun)"
    planrun() {
      read -r -t 60 -u "$old" _ || return 1
      pl_planrun "$@"
      echo "$?" >&"$end"
    }
    ( plansave() { echo "$1" > "$STUB/id"; return 1; }
      plancmd start --cli claude --model claude-sonnet-5-5 --effort high "$STUB/pl-msg"
    ) && exit 3
    id=$(cat "$STUB/id") || exit 4
    d=$PLANS/$id
    jq -se "length == 1 and .[0].role == \"user\"" "$d/messages.jsonl" >/dev/null && [ -z "$(ls -A "$d/runs")" ] || exit 5
    planrun() { read -r -t 60 -u "$new" _ && pl_planrun "$@"; }
    plancmd resume "$id" || exit 6
    echo go >&"$old"
    read -r -t 60 -u "$end" rc && [ "$rc" = 1 ] && [ ! -e "$d/runs/1.out" ] && [ ! -e "$CARDS/plans/$id.1" ] &&
      [ ! -s "$STUB/pl-args" ] && [ ! -s "$PLANS/spend.jsonl" ] || exit 7
    echo go >&"$new"'
  [ "$RC" = 0 ] || fail "failed launch took the retry or left files or spend ($RC): $(cat "$T/$CASE/run.out")"
  id=$(cat "$STUB/id")
  pl_wait "$id" 'done'
  [ "$(wc -l < "$STUB/pl-args")" = 1 ] && grep -qF "what next?" "$STUB/pl-prompt" &&
    jq -se 'length == 1 and .[0].run == 1 and .[0].usd != null' "$ST/plans/spend.jsonl" >/dev/null ||
    fail "resume did not run and price the unanswered prompt exactly once"
}

# After a failed publication, resume used the preceding chat's mode and discarded the mockup.
t_planpublishmockup() {
  local id
  pl_setup
  id=$(loop plan start --cli claude --model claude-sonnet-5-5 --effort high "$STUB/pl-msg") || fail "start chat"
  pl_wait "$id" 'done'
  touch "$STUB/pl-read"
  printf '<!-- From: a.txt -->\n<html><style></style><body>retry</body></html>' > "$STUB/pl-answer"
  # shellcheck disable=SC2016 # expanded in fx_in
  fx_in '. "$HERE/lib/planrun.sh" && . "$HERE/lib/planreview.sh" || exit 2
    plansave() { return 1; }
    plancmd mockup '"$id"' "$STUB/pl-msg"'
  [ "$RC" = 1 ] && grep -qF "plan resume $id" "$T/$CASE/run.out" || fail "mockup publication did not fail as expected"
  loop plan list | jq -e '.[0] | .state == "done" and .unanswered' >/dev/null ||
    fail "Board cannot retry the unpublished turn after done"
  loop plan resume "$id" || fail "resume mockup"
  pl_wait "$id" 'done'
  [ "$(pl_rec "$id" .mockupRun)" = 2 ] && grep -qF '<body>retry</body>' "$ST/plans/$id/artifacts/mockup/v1" ||
    fail "resume lost the unpublished turn's mockup"
}

# Bug it catches: plan list on a host that never planned failed, or made the plans folder.
t_planfresh() {
  setup '[]'
  [ "$(loop plan list)" = '[]' ] || fail "plan list with no plan did not print []: $(loop plan list 2>&1)"
  [ ! -e "$ST/plans" ] || fail "plan list made the plans folder"
}
# Bug it catches: a Claude plan ran on a belt seat or with tools that write, or with no streamed text; or it ran on
# the default login, whose usage limit the cards' guard reads, when the host has an account no card uses; or its
# start event said it shares the cards' account (issue 3194), so the Plan page warned of a spend it does not make.
t_planclaude() {
  pl_launch claude claude-sonnet-5-5 high '--model claude-sonnet-5-5 --effort high --permission-mode default --tools Read,Grep,Glob'
  [ "$(cat "$STUB/pl-env")" = "$T/$CASE/plan-acct" ] || fail "the Claude plan did not run on the account no card uses: $(cat "$STUB/pl-env")"
  jq -se 'map(select(.kind == "start")) | length == 1 and all(has("sharedAccount") | not)' "$ST"/plans/*/events.jsonl > /dev/null \
    || fail "the start event of a plan on an account no card uses has sharedAccount: $(cat "$ST"/plans/*/events.jsonl)"
}
# Bug it catches: a Codex plan ran outside the read-only sandbox, or on another effort.
t_plancodex() { pl_launch codex gpt-6.1-sol low ' -s read-only -c approvals_reviewer="auto_review" ' '-m gpt-6.1-sol -c model_reasoning_effort="low"'; }
# Bug it catches: an OpenCode plan lost its provider-qualified model, its effort (the model's variant) or its
# read-only agent.
t_planopencode() {
  pl_launch opencode opencode:prov/mod-1 high '--agent conveyor-readonly' '-m prov/mod-1#high'
  jq -e '.kind == "start"' "$STUB/at-fork" >/dev/null || fail "the runner could write text before start"
}
# Bug it catches: an Antigravity plan ran out of agy's sandbox, or with no effort.
t_planagy() { pl_launch antigravity gemini-4-neon high '--model gemini-4-neon --effort high --sandbox'; }
# Bug it catches: a seat the CLI cannot take (an effort not in EFFORTS, an OpenCode model with no provider, an unknown
# CLI, an Antigravity effort agy does not list the model with) started a run, or left a plan behind. After #3917 no
# list restricts which model name an installed CLI may run.
t_planseat() {
  local out rc a c m e
  pl_setup
  for a in 'claude claude-sonnet-5-5 huge' 'opencode mod-1 high' 'gemini x high' 'antigravity gemini-4-neon max'; do
    read -r c m e <<<"$a"
    out=$(loop plan start --cli "$c" --model "$m" --effort "$e" "$STUB/pl-msg" 2>&1); rc=$?
    [ "$rc" = 2 ] && [[ $out == *"nothing started"* ]] || fail "plan start --cli $c --model $m --effort $e was not refused (exit $rc): $out"
  done
  [ ! -e "$STUB/pl-args" ] && ! compgen -G "$ST/plans/*/" > /dev/null || fail "a refused start ran a CLI or left a plan: $(ls "$ST/plans" 2>&1)"
}
# Issue 3194. Bug it catches: on a host whose one Claude login is the cards' (no account in the host file), each Claude
# plan was refused, though the usage guard (50%) did not hold the cards back (a reading of 26%); or the plan ran with
# no word that it spends the cards' usage limit (its start event's sharedAccount, which the Plan page reads). While the
# guard holds the cards back on that login (a reading of 62%), the start is refused with the text that says so, and
# leaves no second plan.
t_planshared() {
  local id out rc h=$XDG_CONFIG_HOME/conveyor/host.json
  pl_setup
  jq '.accounts = []' "$h" > "$h.new" && mv "$h.new" "$h" || fail "the host file's accounts could not be taken out"
  loop control guard 50 > /dev/null || fail "control guard 50 was refused"
  jq -cn '{time: (now | todate), pct: 26}' > "$ST/limit.jsonl" || fail "the reading could not be written"
  id=$(loop plan start --cli claude --model claude-sonnet-5-5 --effort high "$STUB/pl-msg" 2> "$T/$CASE/err") \
    || fail "a Claude plan on the cards' only login, under the guard, was refused: $(cat "$T/$CASE/err")"
  pl_wait "$id" 'done'
  [ "$(cat "$STUB/pl-env")" = default ] || fail "the plan did not run on the default login: $(cat "$STUB/pl-env")"
  [ "$(jq -sc 'map(select(.kind == "start") | .sharedAccount)' "$ST/plans/$id/events.jsonl")" = '[true]' ] \
    || fail "the start event does not say the plan shares the cards' account: $(cat "$ST/plans/$id/events.jsonl")"
  jq -cn '{time: (now | todate), pct: 62}' >> "$ST/limit.jsonl" || fail "the reading could not be written"
  out=$(loop plan start --cli claude --model claude-sonnet-5-5 --effort high "$STUB/pl-msg" 2>&1); rc=$?
  [ "$rc" = 2 ] && [[ $out == *"the usage limit holds the cards back now: the plan can start when it lets them go on, or with an account for plans in the host file ($h); nothing started"* ]] \
    || fail "a Claude plan on the cards' only login was not refused while the guard holds the cards back (exit $rc): $out"
  [ "$(compgen -G "$ST/plans/*/" | wc -l)" = 1 ] && [ "$(wc -l < "$STUB/pl-args")" = 1 ] || fail "the refused start ran a CLI or left a plan: $(ls "$ST/plans")"
}
# Bug it catches: when `agy models` fails, planseat() either refused a plan step on the stored seat instead of falling
# back to EFFORTS.antigravity (#3917), or skipped the effort check and let an unsupported effort (huge) start a run.
t_planagynolist() {
  local id out rc
  pl_setup
  id=$(loop plan start --cli antigravity --model gemini-4-neon --effort high "$STUB/pl-msg") || fail "plan start on agy failed"
  pl_wait "$id" 'done'
  touch "$STUB/pl-nolist"
  loop plan step "$id" "$STUB/pl-msg" || fail "a step with agy's list unread failed"
  pl_wait "$id" 'done'
  [ "$(wc -l < "$STUB/pl-args")" = 2 ] || fail "a step with agy's list unread did not run: $(cat "$STUB/pl-args")"
  out=$(loop plan start --cli antigravity --model gemini-4-neon --effort huge "$STUB/pl-msg" 2>&1); rc=$?
  [ "$rc" = 2 ] && [[ $out == *"nothing started"* ]] && [ "$(wc -l < "$STUB/pl-args")" = 2 ] \
    || fail "a start at huge with agy's list unread was not refused (exit $rc): $out; $(cat "$STUB/pl-args")"
}

# Bug it catches: plango() skipped planseat() when no seat flags were given, letting plan step or plan resume start on
# a stored effort that `agy models` no longer lists for the plan's model; or planseat() refused an unlisted model
# instead of falling back to EFFORTS.antigravity (#3917).
t_planagydropped() {
  local id out rc
  pl_setup
  id=$(loop plan start --cli antigravity --model gemini-4-neon --effort high "$STUB/pl-msg") || fail "plan start on agy failed"
  pl_wait "$id" 'done'
  echo 'gemini-4-neon-low  Gemini 4 Neon (low)' > "$STUB/pl-agymodels"
  out=$(loop plan step "$id" "$STUB/pl-msg" 2>&1); rc=$?
  [ "$rc" = 2 ] && [[ $out == *"takes the effort low, not high"*"nothing started"* ]] && [ "$(wc -l < "$STUB/pl-args")" = 1 ] \
    || fail "plan step on a stored agy effort no longer listed was not refused (exit $rc): $out; $(cat "$STUB/pl-args")"
  jq '.state = "stopped"' "$ST/plans/$id/plan.json" > "$ST/plans/$id/plan.json.new" \
    && mv "$ST/plans/$id/plan.json.new" "$ST/plans/$id/plan.json" || fail "plan state"
  out=$(loop plan resume "$id" 2>&1); rc=$?
  [ "$rc" = 2 ] && [[ $out == *"takes the effort low, not high"*"nothing started"* ]] && [ "$(wc -l < "$STUB/pl-args")" = 1 ] \
    || fail "plan resume on a stored agy effort no longer listed was not refused (exit $rc): $out; $(cat "$STUB/pl-args")"
  echo 'gemini-4-carbon-high  Gemini 4 Carbon (high)' > "$STUB/pl-agymodels"
  loop plan step "$id" "$STUB/pl-msg" || fail "plan step on an unlisted agy model failed"
  pl_wait "$id" 'done'
  [ "$(wc -l < "$STUB/pl-args")" = 2 ] || fail "plan step on an unlisted agy model did not run: $(cat "$STUB/pl-args")"
}

# Issue 3893. Bug it catches: a shot whose attachment file is missing broke the run or emitted a stale path instead
# of "Reference screenshot <name>: its file is missing".
t_planshotmissing() {
  local id path base
  pl_setup_nohost
  printf '\211PNG\r\n\032\n' > "$STUB/screen"
  id=$(loop plan start --shot screen "$STUB/screen" --cli claude --model claude-sonnet-5-5 --effort high - <<< "Explain") || fail "start with screenshot"
  pl_wait "$id" 'done'
  path=$(pl_rec "$id" '.shots[0].path'); base=${path##*/}
  rm -f "$path" || fail "could not remove attachment"
  loop plan step "$id" "$STUB/pl-msg" || fail "step with missing screenshot failed"
  pl_wait "$id" 'done'
  grep -Fxq "Reference screenshot screen: its file is missing" "$STUB/pl-prompt" \
    && ! grep -Fq ".rv/shots/$base" "$STUB/pl-prompt" \
    || fail "missing screenshot line wrong or stale path kept: $(cat "$STUB/pl-prompt")"
}

# Issue 3893. Bug it catches: a failed screenshot copy let the run proceed with a missing image or left <wt>.rv behind.
# Uses a directory in place of the file so the copy fails even when running as root.
t_planshotfail() {
  local id path wt
  pl_setup_nohost
  printf '\211PNG\r\n\032\n' > "$STUB/screen"
  id=$(loop plan start --shot screen "$STUB/screen" --cli claude --model claude-sonnet-5-5 --effort high - <<< "Explain") || fail "start with screenshot"
  pl_wait "$id" 'done'
  path=$(pl_rec "$id" '.shots[0].path')
  rm -f "$path" && mkdir "$path" || fail "could not replace attachment with directory"
  wt=$T/$CASE/cards/plans/$id.2
  fx_in ". \"\$HERE/lib/planrun.sh\" && . \"\$HERE/lib/planreview.sh\" && planprompt '$id' '' '' '$wt'"
  [ "$RC" = 0 ] && ! grep -Fq "its file is missing" "$T/$CASE/run.out" && ! grep -Fq ".rv/shots/" "$T/$CASE/run.out" \
    || fail "planprompt misreported directory shot: $(cat "$T/$CASE/run.out")"
  loop plan step "$id" "$STUB/pl-msg" || fail "step failed to launch"
  pl_wait "$id" failed
  [ "$(pl_rec "$id" .reason)" = "the screenshot screen could not be copied for the planner" ] \
    || fail "unexpected failure reason: $(pl_rec "$id" .reason)"
  [ ! -e "$wt" ] && [ ! -e "$wt.rv" ] || fail "worktree or .rv folder left behind after failed copy"
}

# Issue 3893. Bug it catches: plan review's worktree setup (prvreview()) omitted copying screenshots into <wt>.rv/shots/
# or left <wt>.rv behind when the review ended.
t_planshotreview() {
  local id path base wt
  pl_setup
  printf '\211PNG\r\n\032\n' > "$STUB/screen"
  cat > "$STUB/pl-answerer" <<EOF
#!/usr/bin/env bash
for f in "\$PWD.rv/shots/"*; do
  [ -f "\$f" ] && cp "\$f" "\$STUB/review-shot" && echo "\${f##*/}" > "\$STUB/review-shot-name"
done
echo '{"findings":[]}'
EOF
  chmod +x "$STUB/pl-answerer"
  id=$(loop plan start --shot screen "$STUB/screen" --cli claude --model claude-sonnet-5-5 --effort high - <<< "Explain") || fail "start with screenshot"
  pl_wait "$id" 'done'
  path=$(pl_rec "$id" '.shots[0].path'); base=${path##*/}; wt=$T/$CASE/cards/plans/$id.review1
  mkdir -p "$ST/plans/$id/artifacts/decision" && printf '%s\n' '{"plan":"plan","mockup":"stage1","issues":[{"title":"a","body":"b"},{"title":"c","body":"d"}]}' \
    > "$ST/plans/$id/artifacts/decision/batch" || fail "batch could not be written"
  loop plan review "$id" --seat claude,claude-sonnet-5-5,high,arch > "$T/$CASE/rev.out" || fail "plan review failed: $(cat "$T/$CASE/rev.out")"
  [ "$(cat "$STUB/review-shot-name")" = "$base" ] && cmp "$path" "$STUB/review-shot" \
    || fail "review worktree did not receive matching screenshot copy"
  [ ! -e "$wt.rv" ] || fail "review .rv folder was left behind"
}

# Issue 3902. Bug it catches: plan resume rejected --cli/--model/--effort or dropped them instead of passing them to
# plango(), so users recovering from a failed or stopped turn could not switch seats.
t_planresumeseat() {
  local id=0123456789ab d out rc
  pl_setup_nohost
  d=$ST/plans/$id
  mkdir -p "$d" && chmod 700 "$ST/plans" "$d" || fail "plan dir"
  jq -cn --arg id "$id" '{id:$id, planRev:2, cli:"claude", model:"claude-sonnet-5-5", effort:"high", planusd:5, state:"stopped", run:1, pid:null, pstart:null, kind:"chat"}' > "$d/plan.json"
  echo '{"run":1,"role":"user","text":"what next?"}' > "$d/messages.jsonl"
  out=$(loop plan resume "$id" --cli codex --model m --effort "" --rev 2 2>&1); rc=$?
  [[ $rc = 2 && $out = *"plan resume takes <id> [--cli <cli> --model <model> --effort <effort>] [--rev <planRev>], not: $id --cli codex --model m --effort  --rev 2; nothing started" ]] \
    || fail "resume with empty effort (exit $rc): $out"
  out=$(loop plan resume "$id" --rev 2 --cli codex --model gpt-6.1-sol --effort low 2>&1); rc=$?
  [[ $rc = 2 && $out = *"plan resume takes <id> [--cli <cli> --model <model> --effort <effort>] [--rev <planRev>]"* ]] \
    || fail "resume with --rev before --cli (exit $rc): $out"
  out=$(loop plan resume "$id" --cli codex --model gpt-6.1-sol 2>&1); rc=$?
  [[ $rc = 2 && $out = *"resume <id> [--cli <cli> --model <model> --effort <effort>] [--rev <planRev>]"* ]] \
    || fail "resume with partial seat flags (exit $rc): $out"
  out=$(loop plan resume "$id" --cli codex --model gpt-6.1-sol --effort huge --rev 2 2>&1); rc=$?
  [ "$rc" = 2 ] && [[ $out == *"nothing started"* ]] && [ "$(pl_rec "$id" '[.cli, .model, .effort, .run] | join(" ")')" = 'claude claude-sonnet-5-5 high 1' ] \
    || fail "resume on an effort codex does not take was not refused or changed the plan (exit $rc): $out; $(pl_rec "$id" .)"
  out=$(loop plan resume "$id" --cli codex --model gpt-6.1-sol --effort low --rev 1 2>&1); rc=$?
  [ "$rc" = 2 ] && [[ $out == *"changed since it was read"* ]] && [ "$(pl_rec "$id" '[.cli, .run] | join(" ")')" = 'claude 1' ] \
    || fail "resume with stale --rev was not refused or changed the plan (exit $rc): $out; $(pl_rec "$id" .)"
  loop plan resume "$id" --cli codex --model gpt-6.1-sol --effort low --rev 2 || fail "plan resume with seat override failed"
  pl_wait "$id" 'done'
  [ "$(tail -n 1 "$STUB/pl-args" | cut -d ' ' -f 1)" = codex ] || fail "resumed turn did not run on codex: $(cat "$STUB/pl-args")"
  [ "$(pl_rec "$id" '[.cli, .model, .effort, .run] | join(" ")')" = 'codex gpt-6.1-sol low 2' ] \
    || fail "plan record did not keep resume seat override: $(pl_rec "$id" .)"
  jq -se 'map(select(.run == 2 and .kind == "start")) | length == 1 and .[0].cli == "codex" and .[0].model == "gpt-6.1-sol" and .[0].effort == "low"' \
    "$d/events.jsonl" > /dev/null || fail "start event of resumed run did not record new seat: $(cat "$d/events.jsonl")"
  [ "$(jq -sc 'map(.role)' "$d/messages.jsonl")" = '["user","assistant"]' ] \
    || fail "resumed run did not save its answer: $(cat "$d/messages.jsonl")"
}

# Issue 4789. Bugs it catches: the form's bullet on stored or shared state, which a saved draft message holds, went into
# each later chat and mockup prompt; or leaving it out took other rules of form or the owner's own words with it. The
# draft's form words the bullet in another way than the shipped one that later turns read, as after an upgrade. Run 1 is
# a draft saved before the line was kept (no draftOnly). In both drafts the owner typed the bullet and a line with %%.
t_plandraftonly() {
  local d=$T/$CASE k own rest got
  setup '[]'
  own=$'Default the allocation to 100%%\n- For stored or shared state, list its writers.'
  printf '%s' "$own" > "$d/own" && sed 's/^- For stored or shared state, .*/- For stored or shared state, list its writers./' "$SRC/lib/plan-issue-form.md" > "$d/form" \
    && sed 's/stored or shared state/kept state/' "$d/form" > "$d/nokey" || fail "the forms could not be written"
  # shellcheck disable=SC2016 # expanded where fx_in runs it
  fx_in '. "$HERE/lib/issueform.sh" && . "$HERE/lib/planrun.sh" && . "$HERE/lib/planreview.sh" || exit 1
    planrun() { :; }; planseat() { :; }; planspent() { echo 0; }
    p=0000000000a1 kd=$T/$CASE shipped=$PLANFORM; mkdir -p "$PLANS/$p/artifacts/decision" || exit 1
    jq -cn "{id: \"D-01\", title: \"Store\", options: [{id: \"A\", name: \"a\"}, {id: \"B\", name: \"b\"}], chosen: \"A\"}" > "$PLANS/$p/artifacts/decision/d1" || exit 1
    jq -cn --arg p "$p" "{id: \$p, planRev: 1, cli: \"claude\", model: \"claude-sonnet-5-5\", effort: \"high\", planusd: 5, state: \"done\", run: 1, pid: null, pstart: null, created: \"2026-01-01T00:00:00Z\"}" > "$PLANS/$p/plan.json" \
      && { planline 1 user "Old: $(< "$kd/own")" "{\"mode\":\"draft\"}"; planline 1 assistant "Noted."; } > "$PLANS/$p/messages.jsonl" || exit 1
    # <name> <plan command>...: the turn run, its prompt kept as <name>, and its end and answer as a runner gives them.
    turn() {
      local o=$1 n; shift
      plancmd "$@" || exit 3
      wait; n=$(jq -r .run "$PLANS/$p/plan.json")
      cp "$PLANS/$p/runs/$n.$(jq -r .runId "$PLANS/$p/plan.json").prompt" "$kd/$o" \
        && planline "$n" assistant "Noted." >> "$PLANS/$p/messages.jsonl" && planwrite "$p" ".state = \"done\"" || exit 4
    }
    PLANFORM=$kd/nokey; plancmd draft "$p" 2> "$kd/err"; echo "nokey $? run $(jq -r .run "$PLANS/$p/plan.json")"
    PLANFORM=$kd/form; turn draft draft "$p" "$kd/own"
    PLANFORM=$shipped; echo "What next?" > "$kd/say"
    turn chat step "$p" "$kd/say"; turn mockup mockup "$p" "$kd/say"; turn again draft "$p"'
  [ "$RC" = 0 ] && grep -qx 'nokey 2 run 1' "$d/run.out" && grep -qF 'do not have exactly one line with "stored or shared state": install the plugin again' "$d/err" \
    || fail "the turns did not run, or a form with no line on state was not refused (exit $RC): $(cat "$d/run.out" "$d/err")"
  rest=$(grep -v '^- For stored or shared state, ' "$d/form")
  for k in chat mockup; do
    got=$(<"$d/$k")
    [[ $got == *"Old: $own"$'\n'*"from the owner:"$'\n\n'"$own"$'\n\n'*$'\n\n'"$rest"$'\n'* ]] && [ "$(grep -c '^- For stored or shared state, ' "$d/$k")" = 2 ] \
      || fail "the $k prompt after a draft had the form's bullet on state, or lost the owner's words or another rule: $got"
  done
  for k in draft again; do
    [[ $(<"$d/$k") == *"$own"$'\n\n'*$'\n\n'"$(<"$d/form")"$'\n'* ]] || fail "the $k turn's prompt did not hold the whole form: $(cat "$d/$k")"
  done
}

# Issue 3902. Bug it catches: planrun() interpolated the raw IEEE-754 float remainder into the cap-stop reason
# (e.g. $0.04720000000000013 instead of $0.05) instead of formatting to two decimals while keeping numeric cap checks raw.
t_plancapformat() {
  local id=0123456789ab d
  pl_setup_nohost
  d=$ST/plans/$id
  mkdir -p "$d/runs" && : > "$d/runs/1.captest.prompt" && : > "$d/events.jsonl" && : > "$d/messages.jsonl" || fail "plan dirs"
  jq -cn --arg id "$id" '{id:$id, planRev:1, cli:"claude", model:"claude-sonnet-5-5", effort:"high", planusd:5, state:"running", run:1, runId:"captest", pstart:null}' > "$d/plan.json"
  # shellcheck disable=SC2016 # expanded where fx_in runs it
  fx_in '. "$HERE/lib/planrun.sh" && . "$HERE/lib/planreview.sh" || exit 1
    planexec() { cat > /dev/null; return 143; }
    planwatch() { printf "%s" "$6" > "$T/$CASE/watch-cap"; : > "$PLANS/$1/runs/$2.cap"; cat > /dev/null; }
    planwrite "'"$id"'" ".pid = $BASHPID" && planrun "'"$id"'" 1 0.04720000000000013 "" "" captest'
  [ "$RC" = 0 ] || fail "planrun failed (exit $RC): $(cat "$T/$CASE/run.out")"
  [ "$(cat "$T/$CASE/watch-cap")" = '0.04720000000000013' ] \
    || fail "planwatch did not receive raw numeric remainder: $(cat "$T/$CASE/watch-cap")"
  [ "$(pl_rec "$id" .state)" = stopped ] \
    && [ "$(pl_rec "$id" .reason)" = "the run reached the plan's cap: it had \$0.05 of it left" ] \
    || fail "cap-stop message was not formatted cleanly: $(pl_rec "$id" .)"
}
