#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 300
# Engine cases: the host's CLIs: each seat set to a CLI installed on this host and a model, one that CLI has registered or a name typed in;
# a step whose CLI is gone for a moment waits for it (seatwait()).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/ctlrec.sh"
# The engine folder, as lib.sh sets it: named here too, so the release closure (tools/closure.sh) follows this file's paths.
SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)

# The setup of a CLI case: one folder a CLI, so a case puts each on PATH or leaves it off (on <cli>...: that PATH).
# Each stub lists the models it has registered as the real CLI does: Codex its catalog as JSON (`codex debug models`,
# $STUB/codex-models; a model it hides from users among them), OpenCode one <provider>/<model> a line (`opencode
# models`, with a line that is no model), Claude Code none. Asked anything else, Codex and Claude are lib.sh's stubs,
# Codex keeping its arguments ($STUB/codex-args). No other folder of PATH holds any of the three.
clisetup() { # <issues json>
  local d np=''
  setup "$1"; CLIDIR=$T/$CASE/cli
  mkdir -p "$CLIDIR/claude" "$CLIDIR/codex" "$CLIDIR/opencode"; mv "$STUB/claude" "$CLIDIR/claude/claude"; mv "$STUB/codex" "$STUB/codex-review"; rm "$STUB/opencode"
  echo '{"models":[{"slug":"gpt-a","visibility":"list"},{"slug":"gpt-hidden","visibility":"hide"},{"slug":"gpt-b","visibility":"list"}]}' > "$STUB/codex-models"
  # Each stub names the case's STUB itself: with test.shellAccel the snapshot daemon runs it, and the daemon has not
  # this case's environment, so a stub that read STUB from it read /codex-models (clislist, clisseat).
  { printf '#!/usr/bin/env bash\nexport STUB=%q\n' "$STUB"; cat <<'EOF'
[ "$1 ${2:-}" != "debug models" ] || { cat "$STUB/codex-models"; exit 0; }
printf '%s\n' "$*" >> "$STUB/codex-args"; exec "$STUB/codex-review" "$@"
EOF
  } > "$CLIDIR/codex/codex" # stub: Codex that lists the case's catalog, with no real Codex on a test host
  { printf '#!/usr/bin/env bash\nexport STUB=%q\n' "$STUB"; cat <<'EOF'
[ "$1" = models ] || { touch "$STUB/opencode-ran"; exit 1; }
printf '%s\n' prov/m-1 other/vendor/m-2 'Models cached at 12:00'
EOF
  } > "$CLIDIR/opencode/opencode" # stub: OpenCode that lists two models, with no real OpenCode on a test host
  chmod +x "$CLIDIR"/*/*
  for d in ${PATH//:/ }; do [ -x "$d/claude" ] || [ -x "$d/codex" ] || [ -x "$d/opencode" ] || np+=$d:; done
  NOCLI=${np%:}
}
on() { local c p=''; for c; do p+=$CLIDIR/$c:; done; echo "$p$NOCLI"; } # <cli>...

# A missing flag or a finish denial (even with exit 0) must fail the smoke run.
t_clissmoke() {
  local out c PATH=$PATH BAD='' EXTRA=''
  export BAD EXTRA
  setup '[]'
  out=$(loop nosuch 2>&1)
  [[ $out == *'clis [--smoke [--paid] [<cli>...]]'* ]] || fail "main usage omits clis smoke filters: $out"
  out=$(loop clis --smoke antigravity) || fail "missing agy failed: $out"
  [[ $out == "SKIP antigravity"* ]] || fail "missing agy not skipped: $out"
  mkdir "$STUB/smoke"
  # stub: vary advertised flags and record paid turns separately from free probes.
  cat > "$STUB/probe" <<'EOF'
#!/usr/bin/env bash
case "${0##*/} $*" in
  *" --version") echo 1.0.0 ;;
  "claude --help") echo '-p, --print --output-format --resume' ;;
  "claude --setting-sources  --settings "*" --permission-mode plan --init-only") exit 0 ;;
  "codex --help") echo exec ;;
  "codex exec --help") echo "resume --sandbox${DROP:-}" ;;
  "opencode --help") echo 'opencode run [message..]' ;;
  "opencode run --help") echo '--format --session' ;;
  "agy --help") echo '--input-format --output-format --json-schema --conversation' ;;
  "claude -p "*" --json-schema "*)
    echo claude >> "$STUB/paid"
    echo '{"type":"result","subtype":"success","is_error":false,"structured_output":{"ok":true}}' ;;
  "codex exec "*" --output-schema "*)
    echo codex >> "$STUB/paid"
    while [[ $# -gt 1 && $1 != -o ]]; do shift; done
    echo '{"ok":true}' > "$2"
    exit "${BAD:-0}" ;;
  "opencode run "*" --format json")
    grep -q additionalProperties || exit 2
    echo opencode >> "$STUB/paid"
    echo '{"type":"text","part":{"text":"{\"ok\":true}"}}'
    if [[ -z $BAD ]]; then echo '{"type":"step_finish","part":{"reason":"stop"}}'; fi ;;
  "agy -p  --input-format stream-json "*" --json-schema "*)
    [[ $CONVEYOR_AGY_FORM == 1 ]] || exit 2
    echo agy >> "$STUB/paid"
    echo '{"event":"result","result":{"status":"SUCCESS","structured_output":{"ok":true'"$EXTRA"'}}}' ;;
  *) exit 2 ;;
esac
EOF
  chmod +x "$STUB/probe"
  for c in claude codex opencode agy; do
    ln -s ../probe "$STUB/smoke/$c" || fail "cannot stub $c"
  done
  PATH=$STUB/smoke:$PATH
  loop clis --paid codex 2>/dev/null && fail "accepted --paid without --smoke"
  out=$(loop clis --smoke) || fail "valid CLI contracts failed: $out"
  [[ ! -e $STUB/paid ]] || fail "sent a prompt without --smoke --paid"
  for c in claude codex opencode antigravity; do
    [[ $out == *"PASS $c version"* && $out == *"PASS $c flags"* && $out == *"PASS $c guard"* ]] || fail "missed $c: $out"
  done
  out=$(loop clis --smoke --paid claude codex opencode antigravity codex) || fail "valid paid contracts failed: $out"
  [[ $(<"$STUB/paid") == $'claude\ncodex\nopencode\nagy' ]] || fail "expected one paid turn per CLI: $out"
  for c in claude codex opencode antigravity; do
    [[ $out == *"PASS $c paid"* ]] || fail "missed paid turn for $c: $out"
  done
  out=$(BAD=1 EXTRA=',"other":1' loop clis --smoke --paid codex opencode antigravity) && fail "accepted failed turns: $out"
  [[ $out == *"FAIL codex paid"* && $out == *"FAIL opencode paid"* && $out == *"FAIL antigravity paid"* && $out != *claude* ]] ||
    fail "missed nonzero exit, unfinished text or extra field: $out"
  echo '{}' > "$STUB/empty.json"
  out=$(CONVEYOR_CARD_SETTINGS=$STUB/empty.json loop clis --smoke claude) && fail "accepted Claude without hooks: $out"
  [[ $out == *"FAIL claude guard"* ]] || fail "missed the absent Claude guard: $out"
  out=$(DROP=-other loop clis --smoke codex) && fail "accepted --sandbox-other for --sandbox: $out"
  [[ $out == *"FAIL codex flags"* && $out != *claude* ]] || fail "wrong CLI or failure: $out"
  echo 'console.log(JSON.stringify({decision: process.env.CONVEYOR_AGY_FORM === "1" ? "deny" : "auto_approve"}))' > "$STUB/deny.mjs"
  out=$(CONVEYOR_AGY_GUARD=$STUB/deny.mjs loop clis --smoke antigravity) && fail "accepted a finish denial: $out"
  [[ $out == *"FAIL antigravity guard"* ]] || fail "missed the finish denial: $out"
}

# Bug: the Board's seat lists were the pack's models.allowed, so a CLI installed on the host was offered only when its
# models were written into the pack, and one that was not installed was offered all the same. Here the report names
# exactly the CLIs on PATH and the models each one lists (Codex's hidden one and OpenCode's line that is no model left
# out; Claude Code, which lists none, with null, so the Board takes a typed name); each seat is offered them with the
# efforts its CLI takes there (the OpenCode builder OpenCode's six too: bug, it was offered none), the judge the reviewer's CLI too; a CLI taken off PATH
# is gone from the snapshot at once, though the report read before still names it; and the snapshot runs no CLI while
# that report is younger than CLI_TTL (Codex, asked then, would list none: its catalog is gone).
# Bug: a snapshot never read the CLIs' models, so on a host where the loop had never run (no host's report) the Board's
# snapshot path, `conveyor.sh snapshot` over ssh with no `watch` feed, offered Codex and OpenCode with no models, and
# kept offering a model list CLI_TTL old. Here the first snapshot reads them and keeps the report, and one taken once
# that report is CLI_TTL old reads them again.
# Bug: Claude Code lists no models, so the Builder's model was a text box while the Judge's was a list. Each seat is
# given the pack's models.allowed by CLI (the judge's with the reviewer's Codex too), the list the Board offers then.
# One case, one setup: as two cases (clislist, clisfresh) the file used 12.6 CPU s in a card's test step, over its 8.
t_clislist() {
  clisetup "[$(issue 7 2026-01-01)]"
  export PATH; PATH=$(on claude codex opencode)
  [ ! -e "$ST/clis.json" ] || fail "the case did not start with no host's report"
  out=$(loop snapshot --fresh | jq -c --slurpfile p "$R/.conveyor/project.json" '.modelSettings | [.builder.clis, .reviewer.clis.opencode, .judge.clis],
    [.builder.allowed.claude == $p[0].models.allowed.claude, (.builder.allowed.claude | length > 0), (.judge.allowed | has("codex"))]') || fail "snapshot exited non-zero"
  [ "$(sed -n 1p <<<"$out")" = '[{"claude":{"models":null,"efforts":["low","medium","high","xhigh","max"]},"codex":{"models":["gpt-a","gpt-b"],"efforts":["minimal","low","medium","high","xhigh"]},"opencode":{"models":["prov/m-1","other/vendor/m-2"],"efforts":["minimal","low","medium","high","xhigh","max"]}},{"models":["prov/m-1","other/vendor/m-2"],"efforts":["minimal","low","medium","high","xhigh","max"]},{"claude":{"models":null,"efforts":["low","medium","high","xhigh","max"]},"codex":{"models":["gpt-a","gpt-b"],"efforts":["minimal","low","medium","high","xhigh"]},"opencode":{"models":["prov/m-1","other/vendor/m-2"],"efforts":["minimal","low","medium","high","xhigh","max"]}}]' ] \
    || fail "a snapshot on a host with no report does not offer each seat the installed CLIs and the models they list (the judge the reviewer's Codex too): $out"
  [ "$(sed -n 2p <<<"$out")" = '[true,true,true]' ] || fail "the seats are not given the pack's models by CLI, or the judge is not offered the reviewer's: $out"
  [ "$(jq -c .clis.codex "$ST/clis.json" 2>/dev/null)" = '["gpt-a","gpt-b"]' ] || fail "the snapshot did not keep the host's report: $(cat "$ST/clis.json" 2>&1)"
  rm "$STUB/codex-models"
  out=$(PATH=$(on claude codex) loop snapshot --fresh | jq -c '[.modelSettings.builder.clis | keys, .codex.models] + [.modelSettings.judge.clis | keys]')
  [ "$out" = '[["claude","codex"],["gpt-a","gpt-b"],["claude","codex"]]' ] \
    || fail "OpenCode, no longer on PATH, is still offered, or a snapshot with a young report ran Codex: $out"
  echo '{"models":[{"slug":"gpt-c","visibility":"list"}]}' > "$STUB/codex-models"
  jq -c '.at = 0' "$ST/clis.json" > "$ST/clis.old" && mv "$ST/clis.old" "$ST/clis.json" || fail "the host's report was not aged"
  out=$(loop snapshot --fresh | jq -c .modelSettings.reviewer.clis.codex.models) || fail "snapshot exited non-zero"
  [ "$out" = '["gpt-c"]' ] || fail "a snapshot with a report CLI_TTL old did not read Codex's models again: $out"
  echo '{"models":[{"slug":"gpt-a","visibility":"list"},{"slug":"gpt-hidden","visibility":"hide"}]}' > "$STUB/codex-models"
  [ "$(loop clis)" = '{"claude":null,"codex":["gpt-a"],"opencode":["prov/m-1","other/vendor/m-2"]}' ] \
    || fail "the host's report is not each installed CLI with the models it lists, read afresh: $(loop clis)"
  [ ! -e "$STUB/opencode-ran" ] || fail "a snapshot ran OpenCode for something other than its models"
}

# Bugs: a seat ran the CLI its model's name or the pack's list pointed to, not the one it was set to, or a model the
# pack or the CLI does not list could not be set; a seat set to a CLI that is gone ran something else, or started and
# failed in the card, instead of the loop refusing it with a message that names it; the Board is not told the seat
# cannot start, or is told so for a model its CLI does not list.
t_clisseat() {
  clisetup "$(jq -cs . <(issue 7 2026-01-01) <(issue 8 2026-01-02))"
  export PATH; PATH=$(on claude codex opencode)
  echo "$GO" > "$STUB/review.1"
  # gpt-b is Codex's name and in none of the pack's lists: set to Claude, Claude runs it.
  [ "$(ctlrec model claude gpt-b high | jq -cS .model)" = '{"cli":"claude","effort":"high","model":"gpt-b"}' ] \
    && [ "$(ctlrec reviewer codex gpt-a low | jq -cS .reviewer)" = '{"cli":"codex","effort":"low","model":"gpt-a"}' ] || fail "the seats were not set to the CLI and model named"
  # A model Codex does not list (the Board's Other…) is taken and stored as typed (#441); before, it was refused.
  [ "$(ctlrec judge codex some-unlisted-model | jq -cS .judge)" = '{"cli":"codex","effort":null,"model":"some-unlisted-model"}' ] \
    && [ "$(jq -c .judge "$ST/control.json")" = '{"cli":"codex","model":"some-unlisted-model","effort":null}' ] \
    || fail "a judge model Codex does not list was refused or not stored: $(jq -c .judge "$ST/control.json" 2>&1)"
  loop run --only 7 >/dev/null 2>&1 || fail "run of #7 exited non-zero: $(st 'select(.issue == 7) | [.step, .reason] | join(" ")')"
  [ "$(cut -d' ' -f1-5 "$STUB/sessions")" = '-p --model gpt-b --effort high' ] || fail "the builder did not run Claude on gpt-b at high: $(cat "$STUB/sessions")"
  grep -q -- '-m gpt-a -c model_reasoning_effort="low"' "$STUB/codex-args" && [ "$(st 'select(.issue == 7 and .step == "review") | .model')" = gpt-a ] \
    && [ -n "$(st 'select(.issue == 7 and .step == "landed") | .sha')" ] || fail "the reviewer did not run Codex on gpt-a at low, or the card did not land: $(cat "$STUB/codex-args") $(st 'select(.issue == 7) | .step' | tr '\n' ' ')"
  # Bug (#3053): no line named the CLI that ran it. Each names its seat's, not one its model's name suggests (gpt-b ran on Claude).
  [ "$(st 'select(.issue == 7 and (.step | IN("build", "review"))) | "\(.step) \(.cli)"' | tr '\n' ' ')" = 'build claude review codex ' ] \
    || fail "the build and review lines do not name the CLI of their seat: $(st 'select(.issue == 7 and (.step | IN("build", "review"))) | [.step, .model, .cli]' | tr '\n' ' ')"
  # OpenCode set, then gone: the loop starts no card and names the seat, its CLI and why.
  loop control reviewer opencode prov/m-1 >/dev/null || fail "the reviewer was not set to OpenCode"
  out=$(PATH=$(on claude codex) loop run --only 8 2>&1) && fail "a run with the reviewer's CLI gone exited zero"
  grep -q 'the reviewer is set to opencode prov/m-1, and opencode is not installed on this host (not on PATH): the reviewer does not start' <<<"$out" \
    && [ -z "$(st 'select(.issue == 8)')" ] && [ ! -e "$STUB/opencode-ran" ] || fail "a reviewer whose CLI is gone started, or the loop did not say why: $out"
  [ "$(PATH=$(on claude codex) loop snapshot --fresh | jq -r .modelSettings.reviewer.missing)" = 'opencode is not installed on this host (not on PATH)' ] \
    || fail "the Board is not told the reviewer's CLI is gone: $(PATH=$(on claude codex) loop snapshot --fresh | jq -c .modelSettings.reviewer)"
  # A model Codex does not list, once the report is read again: no reason the seat cannot start (#441: a typed name is
  # given to the CLI, and fails in the card when the CLI cannot run it). Bug: the Board marked it as one that cannot
  # start, and the loop started no card on it, so a model typed under Other… could never run.
  loop control model codex gpt-a medium >/dev/null && loop control reviewer claude claude-opus-5-5 >/dev/null || fail "the seats were not set"
  echo '{"models":[{"slug":"gpt-b","visibility":"list"}]}' > "$STUB/codex-models"
  jq -c '.at = 0' "$ST/clis.json" > "$ST/clis.old" && mv "$ST/clis.old" "$ST/clis.json" || fail "the host's report was not aged"
  out=$(loop snapshot --fresh | jq -c '[.modelSettings.builder.clis.codex.models, .modelSettings.builder.missing]')
  [ "$out" = '[["gpt-b"],null]' ] || fail "a builder set to a model Codex does not list is marked as one that cannot start: $out"
}

# A card's review step alone (review(), which checks its seat with seatwait() as a build, fix or test-fix session
# does), in the engine shell of `run`, on a worktree of main with a change staged, with the seat's CLI off PATH; what
# it prints, then rc=<its exit>, in $STUB/rv.out. <kind>: back, the reviewer codex and a report of this host that
# lists it, as an engine before seen wrote it (no seen) and read 100 seconds ago, well within CLI_TTL; never, the
# reviewer OpenCode, which no report of this host has listed, after `control` refused to set it. $CLIDIR/back, empty,
# is on PATH: a moment links the codex stub there, as an update of a CLI (Claude Code's) makes its link again. sleep
# is a function that, for seatwait's pauses, keeps each in $STUB/slept and runs <moment>, so no case waits one out;
# any other sleep sleeps.
clireview() { # <moment> <back | never>
  local m=$1
  clisetup "[$(issue 7 2026-01-01)]"
  export PATH; PATH=$(on claude codex opencode)
  echo "$GO" > "$STUB/review.1"; : > "$STUB/slept"
  if [ "$2" = never ]; then
    PATH=$(on claude codex)
    ! loop control reviewer opencode prov/m-1 >/dev/null 2>&1 || fail "a reviewer on OpenCode, which is not installed, was set"
    loop clis >/dev/null || fail "the host's report was not read"
    jq -c '.reviewer = {cli: "opencode", model: "prov/m-1", effort: null}' "$ST/control.json" > "$STUB/c.new" && mv "$STUB/c.new" "$ST/control.json"
  else
    loop control reviewer codex gpt-a low >/dev/null && loop clis >/dev/null || fail "the reviewer was not set, or the host's report not read"
    mkdir -p "$CLIDIR/back"; PATH=$CLIDIR/back:$(on claude opencode)
    jq -c --argjson t $((EPOCHSECONDS - 100)) 'del(.seen) | .at = $t' "$ST/clis.json" > "$STUB/r.new" && mv "$STUB/r.new" "$ST/clis.json"
  fi
  jq -r .at "$ST/clis.json" > "$STUB/at0"
  mkdir -p "$T/$CASE/cards"
  ( export CONVEYOR_MAIN=$R CONVEYOR_CARDS=$T/$CASE/cards; . "$SRC/conveyor.sh" state-dir > /dev/null \
    && eval "$(grep -e '^\. "\$HERE/lib/' "$SRC/commands/run.sh")" && names \
    && w=$CARDS/c7 && git -C "$MAIN" worktree add -q --detach "$w" && echo two >> "$w/a.txt" && git -C "$w" add a.txt \
    && sleep() { [ "${FUNCNAME[1]}" = seatwait ] || { command sleep "$@"; return; }; echo "$1" >> "$STUB/slept"; eval "$m"; } && # sleep: a stand-in that records seatwait's pauses and runs no wait
    { review "$w" "# Issue: body of the issue"; r=$?; [ ! -e "$w.idle" ] || echo "the wait's idle mark was left"; echo "rc=$r"; } ) > "$STUB/rv.out" 2>&1
}
# Bug (#839): a step that found its seat's CLI missing for a moment (Claude Code updating itself: its link made again)
# failed, and the card was blocked for good though the CLI was back seconds later. Here codex, the reviewer, is back
# at the second check: the review starts and passes, after one pause, and the check read the host's CLIs again (the
# report's read time moved: the cached report, which looks at PATH too, would hide a step that never read it again).
# The report is one an engine before seen wrote: its clis listing codex is enough to wait for it.
t_cliback() {
  # shellcheck disable=SC2016 # expanded in the engine shell (clireview)
  clireview 'ln -s "$CLIDIR/codex/codex" "$CLIDIR/back/codex"' back
  [ "$(tail -n 1 "$STUB/rv.out")" = rc=0 ] && [ "$(wc -l < "$STUB/reviews")" = 1 ] && [ "$(wc -l < "$STUB/slept")" = 1 ] \
    || fail "a review whose CLI was back at the second check did not start, or paused more than once: $(cat "$STUB/rv.out"); pauses: $(cat "$STUB/slept")"
  [ "$(jq -r .at "$ST/clis.json")" -gt "$(cat "$STUB/at0")" ] || fail "the second check did not read the host's CLIs again: $(cat "$ST/clis.json")"
}
# Bug (#839): the card was blocked when the CLI stayed missing, and stayed blocked until someone retried it. Here two
# cards, cap 2, build while codex (the reviewer) is on PATH; codex then goes and stays gone past the checks (four
# each, SEAT_PAUSE apart, not waited out: watchturns): each card waits in its review, not blocked, its live record
# naming codex and the snapshot (the Board, /units) showing that wait, its idle mark standing. The cap is then lowered
# to 1, so the two waits stand past it. Once codex is back, the loop's turns start the reviews in turn, on the cards'
# own worktrees, with no build again and no retry, and both land.
# A real loop, not a call of cliwake(): only run() calls it in a turn. A call alone passed with run() never calling it,
# and with the waiting cards held past a lowered cap.
t_cliwait() {
  local lp g s
  clisetup "$(jq -cs . <(issue 7 2026-01-01) <(issue 8 2026-01-02))"
  export PATH; PATH=$(on claude codex opencode)
  echo "$GO" > "$STUB/review.1"; echo "$GO" > "$STUB/review.2"
  tune '.tunables.live = 1 | .tunables.poll = 1'; mkdir -p "$T/$CASE/cards"
  loop control cap 2 >/dev/null && loop control reviewer codex gpt-a low >/dev/null && loop clis >/dev/null || fail "the cap or the reviewer was not set, or the host's report not read"
  mkdir -p "$CLIDIR/back" && ln -s "$CLIDIR/codex/codex" "$CLIDIR/back/codex"; PATH=$CLIDIR/back:$(on claude opencode)
  # Each build writes a file of its own (no same-file wait), then waits at the case's gate until both have built.
  echo 'echo "${PWD##*-}" > "f${PWD##*-}.txt"; echo "${PWD##*-}" >> "$STUB/built"; flock "$STUB/go.gate" true' > "$STUB/build"
  exec {g}>"$STUB/go.gate" && flock "$g" || fail "the build gate was not taken"
  watchturns
  ( exec {g}>&-; loop run > "$STUB/run.out" 2>&1 ) & lp=$!
  cwstop() { loop control stop >/dev/null; exec {g}>&-; wait "$lp" 2>/dev/null; fail "$@"; }
  wait_until '[ "$(wc -l < "$STUB/built" 2>/dev/null)" = 2 ]' 'cat "$STUB/run.out"' || cwstop "the two cards did not both build"
  rm "$CLIDIR/back/codex"; exec {g}>&-
  # shellcheck disable=SC2016 # expanded by wait_until
  wait_until '[ "$(cat "$T/$CASE/cards/"*.live 2>/dev/null | jq -s "map(select(.cli == \"codex\" and .step == \"review\")) | length")" = 2 ] && [ "$(ls "$T/$CASE/cards/"*.idle 2>/dev/null | wc -l)" -eq 2 ]' \
    'cat "$STUB/run.out"; ls "$T/$CASE/cards"' || cwstop "the two cards do not both wait for codex in their reviews, with their idle marks standing"
  [ "$(grep -cx seatwait "$TURNS")" = 8 ] || cwstop "the two steps did not check four times each, SEAT_PAUSE apart: $(grep -cx seatwait "$TURNS")"
  s=$(loop snapshot --fresh | jq '[.belt[] | select(.live.action // "" | startswith("waiting for codex: the reviewer is set to codex"))] | length')
  [ "$s" = 2 ] || cwstop "the snapshot does not show the two waits for codex: $s"
  [ -z "$(st 'select(.step == "blocked") | .card')" ] || cwstop "a card waiting for codex was blocked: $(st 'select(.step == "blocked") | .reason')"
  loop control cap 1 >/dev/null || cwstop "cap 1 was refused"
  turns 2 # the loop reads cap 1 before codex is back
  ln -s "$CLIDIR/codex/codex" "$CLIDIR/back/codex"
  wait_until '[ "$(st '"'"'select(.step == "landed") | .issue'"'"' | sort | tr "\n" " ")" = "7 8 " ]' 'cat "$STUB/run.out"; ls "$T/$CASE/cards"' \
    || cwstop "the two waiting cards did not both start their reviews and land once codex was back: $(st '"\(.issue) \(.step) \(.reason)"' | tr '\n' ,)"
  wait "$lp" || fail "run exited non-zero: $(cat "$STUB/run.out")"
  [ "$(wc -l < "$STUB/built")" = 2 ] && [ "$(wc -l < "$STUB/reviews")" = 2 ] && [ "$(st 'select(.step == "picked") | .issue' | sort | tr '\n' ' ')" = "7 8 " ] \
    || fail "a card built again or was picked again: built $(tr '\n' ' ' < "$STUB/built"), reviews $(wc -l < "$STUB/reviews"), picks $(st 'select(.step == "picked") | .issue' | tr '\n' ' ')"
}
# A seat set to a CLI that no report of this host has listed is refused at once, with the reason it had before #839,
# also once `control` refused to set a seat to it (it wrote that CLI into the report as installed, so the next read
# kept it as seen).
t_clinever() {
  clireview : never
  [ "$(tail -n 1 "$STUB/rv.out")" = rc=1 ] && [ ! -s "$STUB/slept" ] && [ ! -e "$STUB/reviews" ] \
    && grep -q '^the reviewer is set to opencode prov/m-1, and opencode is not installed on this host (not on PATH): the reviewer does not start' "$STUB/rv.out" \
    || fail "a reviewer set to a CLI this host never had was not refused at once with its reason: $(cat "$STUB/rv.out"); pauses: $(cat "$STUB/slept")"
}

# <commands> in the engine shell of `run`, with Claude Code alone on PATH and $ST/clis.json the report <report json>;
# what they print in $STUB/eng.out. sleep there keeps each pause in $STUB/slept and waits none out.
cliengine() { # <report json> <commands>
  clisetup '[]'
  export PATH; PATH=$(on claude)
  printf '%s\n' "$1" > "$ST/clis.json"; mkdir -p "$T/$CASE/cards"
  ( export CONVEYOR_MAIN=$R CONVEYOR_CARDS=$T/$CASE/cards; . "$SRC/conveyor.sh" state-dir > /dev/null \
    && eval "$(grep -e '^\. "\$HERE/lib/' "$SRC/commands/run.sh")" && names \
    && sleep() { echo "$1" >> "$STUB/slept"; } && eval "$2" ) > "$STUB/eng.out" 2>&1
}
# First setup used built-in seats, missing Codex's first model and choosing Codex even when absent.
t_clisfirstseat() {
  cliengine '{"px":false,"clis":{"codex":["gpt-a","gpt-b"]}}' 'firstseat'
  [ "$(cat "$STUB/eng.out")" = 'claude codex gpt-a' ] || fail "first setup chose the wrong reviewer: $(cat "$STUB/eng.out")"
}
firstseat() {
  local PACK=$STUB/missing HOST=$STUB/routes
  local -A rcli=()
  . "$HERE/lib/setup.sh"
  echo '{"claudeProxy":{},"codexProxy":{}}' > "$HOST"
  routeask || return 1
  printf '%s ' "${rcli[reviewer]}"
  PATH=$(on claude codex)
  routeask || return 1
  echo "${rcli[reviewer]} $(seat reviewer null | jq -r .model)"
}

# A stale first-run reviewer silently fell through to another model. The judge could also switch CLIs.
t_clisdefaults() {
  cliengine '{"clis":{"codex":["gpt-a","gpt-b"]}}' 'firstdefaults' || fail "first seats: $(cat "$STUB/eng.out")"
  [ "$(cat "$STUB/eng.out")" = $'codex gpt-a\ngpt-b\nclaude build-a\nclaude judge-a\noriginal' ] \
    || fail "wrong first seats or default: $(cat "$STUB/eng.out")"
  [ "$(cat "$STUB/default.err")" = 'conveyor: the default model gpt-6.1-sol is not in force; gpt-a is used' ] \
    || fail "wrong default warning: $(cat "$STUB/default.err")"
  # The seat reader alone can pick both replacements silently.
  local defaults=$SRC/lib/control-defaults.json
  grep -Fxq "conveyor: the default model $(jq -r .model.model "$defaults") is not in force; build-a is used" "$STUB/other.err" \
    || fail "missing builder warning: $(cat "$STUB/other.err")"
  grep -Fxq "conveyor: the default model $(jq -r .judge.model "$defaults") is not in force; judge-a is used" "$STUB/other.err" \
    || fail "missing judge warning: $(cat "$STUB/other.err")"
}
firstdefaults() {
  local PACK=$STUB/project.json CONTROL=$STUB/control.json
  PATH=$(on claude codex)
  seat reviewer 2>"$STUB/default.err" | jq -er '.agent + " " + .model' || return 1
  [ ! -e "$CONTROL" ] || return 1
  defaultmodel codex gpt-b 2>>"$STUB/default.err"
  printf '%s\n' "$CTL0" > "$CONTROL"
  jq '.models.allowed = {claude:["build-a"],"claude-reviewer":["judge-a"],codex:["gpt-a"]}' "$R/.conveyor/project.json" > "$PACK"
  { seat builder; seat judge; } 2>"$STUB/other.err" | jq -r '.agent + " " + .model'
  echo '{' > "$PACK"
  defaultmodel claude original 2>>"$STUB/default.err"
  [ "$(<"$CONTROL")" = "$(jq -c 'del(.defaults)' "$CODE/lib/control-defaults.json")" ]
}

# Neon must be selectable both with this project's pack and with no model list.
t_clisneon() {
  cliengine '{}' 'neonchoices' || fail "missing Neon choices: $(cat "$STUB/eng.out")"
}
neonchoices() {
  local PACK choices
  for PACK in "$SRC/../.conveyor/project.json" "$STUB/missing"; do
    modelsallowed choices || return 1
    jq -e '.antigravity == ["gemini-4-neon-" + ("low","medium","high","xhigh")]' <<<"$choices" || return 1
  done
}

# A Claude-only host dropped the login for the Codex reviewer the container installs.
t_clisarm() {
  cliengine '{}' 'firstarm'
  [ "$(cat "$STUB/eng.out")" = 'claude codex' ] || fail "wrong benchmark logins on a Claude-only host: $(cat "$STUB/eng.out")"
}
firstarm() {
  local PACK=$STUB/project.json
  jq 'del(.models.allowed)' "$R/.conveyor/project.json" > "$PACK" || return 1
  . "$HERE/bench/swe_arms.sh"
  swe_logins "$(cat "$HERE/bench/arms/conveyor.json")"
}

# Bug (R80): `control reviewer codex ...` reads codex alone (hostclis codex). With codex gone for a moment and a report
# an engine before seen wrote, that read took codex out of clis and put it on no seen, so the reviewer's step failed at
# once in place of waiting for codex (seatwait()). Here codex, which that report listed, is on seen after the read.
t_cliseenone() {
  cliengine "$(jq -cn '{at: (now | floor), clis: {codex: ["gpt-a"]}}')" 'hostclis codex'
  out=$(jq -c '[.seen, (.clis | has("codex"))]' "$ST/clis.json")
  [ "$out" = '[["claude","codex"],false]' ] || fail "hostclis codex with codex not on PATH, on a report with codex and no seen, left codex off seen: $out $(cat "$STUB/eng.out")"
}
# Bug (R82): engines up to v1.9 wrote clis.<cli>: null for a CLI not installed, and seatwait() took that key as a CLI
# this host had listed, so a card set to it waited for a CLI the host never had. Here, on such a report with no codex
# installed, a step whose seat is on codex fails at once, with no pause.
t_clinull() {
  # shellcheck disable=SC2016 # expanded in the engine shell (cliengine)
  cliengine "$(jq -cn '{at: (now | floor), clis: {codex: null}}')" \
    'seatwait reviewer "{\"model\":\"gpt-a\",\"effort\":\"low\",\"agent\":\"codex\"}" "$CARDS/c7" review; echo "rc=$?"'
  [ "$(tail -n 1 "$STUB/eng.out")" = rc=1 ] && [ ! -s "$STUB/slept" ] && grep -q 'codex is not installed on this host' "$STUB/eng.out" \
    || fail "seatwait for a codex seat, on a report with clis.codex null and no codex installed, did not fail at once: $(cat "$STUB/eng.out"); pauses: $(cat "$STUB/slept" 2>&1)"
}

# Bug (#1516): Claude Code lists no models, so a report of an engine before seen wrote has clis.claude: null whenever it
# is installed, and seatwait() dropped that key as a CLI never listed. A Claude Code that left PATH for a moment during
# an update then failed the step at once, where a Codex seat would have waited. Here, on such a report with no Claude
# Code on PATH, a claude seat is checked SEAT_TRIES times, a pause each, before it fails.
t_cliclaudenull() {
  # shellcheck disable=SC2016 # expanded in the engine shell (cliengine)
  cliengine "$(jq -cn '{at: (now | floor), clis: {claude: null}}')" \
    'PATH=$(on); seatwait reviewer "{\"model\":\"claude-opus-5-5\",\"effort\":\"low\",\"agent\":\"claude\"}" "$CARDS/c7" review; echo "rc=$?"'
  [ "$(tail -n 1 "$STUB/eng.out")" = rc=1 ] && [ "$(wc -l < "$STUB/slept")" = 4 ] \
    || fail "seatwait for a claude seat, on a report with clis.claude null and no seen, with claude gone from PATH, did not wait out its checks: $(cat "$STUB/eng.out"); pauses: $(cat "$STUB/slept" 2>&1)"
}
# Bug (#1516, review E1): an engine before seen wrote clis.claude: null for a Claude Code that was installed and for one
# a `control` request named while it was not (the request wrote the entry before the seat check refused it), so that null
# is no proof Claude Code was ever there. A read made with claude gone from PATH must not save it on seen, or the false
# history stays for good. Bug (#1719, finding 2): that read also took clis.claude out, the only record seatwait() has
# of a Claude Code that was installed, so a step on its claude seat then failed at once. Here a read of claude alone
# leaves seen empty and keeps clis.claude null.
t_cliclaudeseenone() {
  # shellcheck disable=SC2016 # expanded in the engine shell (cliengine)
  cliengine "$(jq -cn '{at: (now | floor), clis: {claude: null}}')" 'PATH=$(on); hostclis claude'
  out=$(jq -c '[.seen, .clis]' "$ST/clis.json")
  [ "$out" = '[[],{"claude":null}]' ] || fail "hostclis claude with claude gone from PATH, on a report with clis.claude null and no seen, saved claude as seen or took clis.claude out: $out $(cat "$STUB/eng.out")"
}
# Bug (#1516, review E1; #1719, finding 2): the same as t_cliclaudeseenone, for the fresh read (its own jq run in hostclis()).
t_cliclaudeseenfresh() {
  # shellcheck disable=SC2016 # expanded in the engine shell (cliengine)
  cliengine "$(jq -cn '{at: (now | floor), clis: {claude: null}}')" 'PATH=$(on); hostclis fresh'
  out=$(jq -c '[.seen, .clis]' "$ST/clis.json")
  [ "$out" = '[[],{"claude":null}]' ] || fail "hostclis fresh with claude gone from PATH, on a report with clis.claude null and no seen, saved claude as seen or took clis.claude out: $out $(cat "$STUB/eng.out")"
}
# Bug (#1719, finding 2): with the report CLI_TTL old, seatready()'s due read inside seatwait() wrote the report again
# with claude gone from PATH and took clis.claude null out before seatwait() looked at it, so the step failed at once.
# Here, on such a report 2 * CLI_TTL old, a claude seat is checked SEAT_TRIES times, a pause each, before it fails.
t_cliclaudestale() {
  # shellcheck disable=SC2016 # expanded in the engine shell (cliengine)
  cliengine "$(jq -cn '{at: (now | floor) - 1200, clis: {claude: null}}')" \
    'PATH=$(on); seatwait reviewer "{\"model\":\"claude-opus-5-5\",\"effort\":\"low\",\"agent\":\"claude\"}" "$CARDS/c7" review; echo "rc=$?"'
  [ "$(tail -n 1 "$STUB/eng.out")" = rc=1 ] && [ "$(wc -l < "$STUB/slept" 2>/dev/null)" = 4 ] \
    || fail "seatwait for a claude seat, on a report 1200 s old with clis.claude null and no seen, with claude gone from PATH, did not wait out its checks: $(cat "$STUB/eng.out"); pauses: $(cat "$STUB/slept" 2>&1)"
}
# Bug (#1719, finding 1): a clis.claude null is also what an engine before seen wrote for a `control` request that named
# claude on a host without Claude Code, and seatwait() made a card of the loop wait for it after its checks, a wait that
# only a Claude Code on PATH ends. Here a loop card's claude seat on such a report fails after its SEAT_TRIES checks and
# leaves no idle mark. The stand-in sleep ends the run after 10 pauses, as the old code's wait has no end.
t_cliclaudeloop() {
  # shellcheck disable=SC2016 # expanded in the engine shell (cliengine)
  cliengine "$(jq -cn '{at: (now | floor), clis: {claude: null}}')" \
    'PATH=$(on) LOOPCARD=1 LIVE=1; sleep() { echo "$1" >> "$STUB/slept"; [ "$(wc -l < "$STUB/slept")" -lt 10 ] || exit 9; }
    seatwait reviewer "{\"model\":\"claude-opus-5-5\",\"effort\":\"low\",\"agent\":\"claude\"}" "$CARDS/c7" review; echo "rc=$?"'
  [ "$(tail -n 1 "$STUB/eng.out")" = rc=1 ] && [ "$(wc -l < "$STUB/slept")" = 4 ] && [ ! -e "$T/$CASE/cards/c7.idle" ] \
    || fail "seatwait (LOOPCARD=1) for a claude seat, on a report with clis.claude null and no seen, with claude never on PATH, did not fail after its checks: $(cat "$STUB/eng.out"); pauses: $(wc -l < "$STUB/slept")"
}

# Bug it catches (issue 1538): a card in its build, fix or rebase step that waited for its seat's CLI started again only
# in a free slot of the cap, and the cap counts it now, so with the cap full of waiting cards a free-slot check would
# leave every one of them waiting for ever. Here two cards wait in their build for claude with the cap at 1: one turn's
# count (turncount()) takes the idle mark off both, and counts both against the cap.
# It calls turncount(): a real loop does not reach a build that waits for its CLI, as a loop holds its pick while a seat's
# CLI is gone (clis()), and the reviews are in t_cliwait.
t_clibuildwake() {
  # shellcheck disable=SC2016 # expanded in the engine shell (cliengine)
  cliengine "$(jq -cn '{at: (now | floor), clis: {claude: null}, seen: ["claude"]}')" \
    'declare -A mine=() took=(); running=0 cap=1 old="" why="" serve=1 mhold="" self=x now=running said=""
     for c in c7 c8; do command tail -f /dev/null & mine[$!]="$c ${c#c}"; echo "{\"step\":\"build\",\"cli\":\"claude\"}" > "$CARDS/$c.live"; : > "$CARDS/$c.idle"; done
     turncount; echo "building=$building idle=$(ls "$CARDS" | grep -c "[.]idle$")"; kill "${!mine[@]}"'
  [ "$(tail -n 1 "$STUB/eng.out")" = "building=2 idle=0" ] \
    || fail "two cards that waited for claude in their build, with the cap at 1, were not both woken and counted against the cap: $(cat "$STUB/eng.out")"
}

# Bug it catches (R245): hostclis() wrote the new host's report to "$CLIS.$$", and $$ is the same in every card's
# subshell, so two cards reading the CLIs at once shared that file: the second card's write emptied it, and the first
# card's mv then made CLIS that empty file. Here card A (a subshell) writes its report and stops at its mv; card B (a
# second subshell of the same shell, so the same $$) opens its own report for writing and stops before it writes; A's
# mv then runs. The CLIS that mv makes must hold A's report. The two stop through mv and jq stubs in their own subshells:
# no other way holds each call at its point in the real hostclis().
t_clisparallel() {
  clisetup "[$(issue 7 2026-01-01)]"
  export PATH; PATH=$(on claude)
  mkfifo "$T/$CASE/atmv" "$T/$CASE/opened" "$T/$CASE/moved" || fail "the case's fifos were not made"
  # shellcheck disable=SC2016 # expanded in the engine shell (fx_in)
  fx_in 'f=$T/$CASE
    ( mv() { if [ "$1" = -f ] && [ "${3:-}" = "$CLIS" ]; then echo > "$f/atmv"; read -r < "$f/opened"; command mv "$@"; local r=$?
          if [ -s "$CLIS" ]; then echo full; else echo empty; fi > "$f/published"; echo > "$f/moved"; return $r; fi; command mv "$@"; }
      hostclis fresh > /dev/null ) &
    read -r < "$f/atmv"
    ( jq() { case "$*" in *"at: (now | floor)"*) echo > "$f/opened"; read -r < "$f/moved" ;; esac; command jq "$@"; }
      hostclis fresh > /dev/null ) &
    wait'
  [ "$(cat "$T/$CASE/published" 2>&1)" = full ] \
    || fail "with two hostclis fresh calls of one \$\$ (card A at its mv, card B with its report opened for writing), A's mv made CLIS an empty file: $(cat "$T/$CASE/published" 2>&1) $(cat "$T/$CASE/run.out")"
  jq -e '.clis == {claude: null}' "$ST/clis.json" > /dev/null || fail "after the two hostclis fresh calls, CLIS is not the host's report: $(cat "$ST/clis.json" 2>&1)"
}

# Bug it catches: `control judge light <model>` checked the model against the host's report as it stood, so a model
# Codex took on since that report was refused until the report aged (`control card <n> judge` reads Codex afresh
# first). Here the report lists gpt-a and gpt-b, then Codex lists gpt-new too: the light judge takes gpt-new, and
# judgelight() gives it on Codex at medium.
t_clisjudgelight() {
  clisetup "[$(issue 7 2026-01-01)]"
  export PATH; PATH=$(on claude codex)
  [ "$(loop clis | jq -c .codex)" = '["gpt-a","gpt-b"]' ] || fail "the host's report does not list gpt-a and gpt-b: $(cat "$ST/clis.json" 2>&1)"
  echo '{"models":[{"slug":"gpt-a","visibility":"list"},{"slug":"gpt-new","visibility":"list"}]}' > "$STUB/codex-models"
  loop control judge light gpt-new > "$T/$CASE/out" 2>&1 || fail "control judge light gpt-new, a model Codex lists now, was refused: $(cat "$T/$CASE/out")"
  fx_in 'judgelight'
  [ "$(jq -cS . "$T/$CASE/run.out" 2>&1)" = '{"agent":"codex","effort":"medium","model":"gpt-new"}' ] \
    || fail "the light judge set to gpt-new is not gpt-new on Codex at medium: $(cat "$T/$CASE/run.out")"
}

# Bugs caught: seat() only resolved 5 seats (missing judgeLight and tests); clis() skipped judge, judgeLight, tests
# (failing to catch an uninstalled CLI before dispatch), or let a stale .cards override from another issue hold every
# card in the loop; unused CLIs in models.allowed failed or repeated warnings on every loop turn instead of warning
# once per change on stderr without failing dispatch (and must run no paid probes).
t_clisseats7() {
  clisetup "[$(issue 7 2026-01-01)]"
  tune '.models.allowed = {claude: ["m"], "claude-reviewer": ["m"], codex: ["gpt-a"], opencode: ["opencode:prov/m-1"], antigravity: ["gem-1"]}'
  # shellcheck disable=SC2016 # expanded in the engine shell (fx_in)
  PATH=$(on claude codex) fx_in '
    # seat() resolves judgeLight and tests (OpenCode prefixing, Antigravity empty default effort).
    c_jl=$(jq -cn "{model:{cli:\"claude\",model:\"m\",effort:\"medium\"},reviewer:{cli:\"codex\",model:\"gpt-a\",effort:\"medium\"},judge:{cli:\"claude\",model:\"m\",effort:\"medium\"},judgeLight:{model:\"opencode:prov/m-1\"},judgeOn:true,fix:null,testFix:null,tests:{cli:\"opencode\",model:\"prov/m-1\",effort:null},cards:{}}")
    echo "jl=$(seat judgeLight "$c_jl")"
    echo "ts=$(seat tests "$c_jl")"
    c_ag=$(jq -c ".tests = {cli:\"antigravity\",model:\"gem-1\",effort:null}" <<<"$c_jl")
    echo "ag=$(seat tests "$c_ag")"
    echo "jl_none=$(seat judgeLight "$c_ag" >/dev/null && echo ok || echo empty)"
    # All 7 project seats validated by clis().
    base=$(jq -cn "{model:{cli:\"claude\",model:\"m\",effort:\"medium\"},reviewer:{cli:\"codex\",model:\"gpt-a\",effort:\"medium\"},judge:{cli:\"claude\",model:\"m\",effort:\"medium\"},judgeLight:null,judgeOn:true,fix:null,testFix:null,tests:null,cards:{}}")
    for spec in \
      "fix|.fix = {cli:\"opencode\",model:\"prov/m-1\",effort:null}" \
      "testFix|.testFix = {cli:\"opencode\",model:\"prov/m-1\",effort:null}" \
      "judge|.judge = {cli:\"opencode\",model:\"prov/m-1\",effort:null}" \
      "judgeLight|.judgeLight = {model:\"opencode:prov/m-1\"}" \
      "tests|.tests = {cli:\"opencode\",model:\"prov/m-1\",effort:null}"; do
      name=${spec%%|*}; filt=${spec#*|}
      jq -c "$filt" <<<"$base" > "$CONTROL"
      out=$(clis 2>"$T/$CASE/err"); rc=$?
      echo "fail:$name:rc=$rc:$(grep -qF "the $name is set to opencode prov/m-1" <<<"$out" && echo named || echo "$out")"
    done
    # judgeOn: false skips judge and judgeLight.
    jq -c ".judge = {cli:\"opencode\",model:\"prov/m-1\",effort:null} | .judgeLight = {model:\"opencode:prov/m-1\"} | .judgeOn = false" <<<"$base" > "$CONTROL"
    out=$(clis 2>"$T/$CASE/err"); echo "judgeoff:rc=$?:out=[$out]:err=$(grep -c "^warning: opencode is listed" "$T/$CASE/err")"
    # A stale .cards override never holds the loop (SEATCARD unset), is checked for that card (SEATCARD=9),
    # and is still included by seatseffective cards (doctor).
    jq -c ".cards = {\"9\": {reviewer: {model: \"opencode:prov/m-1\"}}}" <<<"$base" > "$CONTROL"
    out=$(unset SEATCARD; clis 2>"$T/$CASE/err"); echo "stale_unset:rc=$?:out=[$out]"
    out=$(SEATCARD=9 clis 2>"$T/$CASE/err"); echo "card9_set:rc=$?:$(grep -qF "the reviewer is set to opencode prov/m-1" <<<"$out" && echo named || echo "$out")"
    SEATCARD=7 clis >/dev/null 2>"$T/$CASE/err"; echo "othercard:rc=$?"
    echo "doctor_cards=$(seatseffective "" cards | cut -f1 | grep -c "^card 9 reviewer$")"
    # Unused missing CLIs in models.allowed warn on stderr only, exit 0, and populate no stdout (nocli).
    printf "%s\n" "$base" > "$CONTROL"
    out=$(clis 2>"$T/$CASE/unused.err"); echo "unused:rc=$?:out=[$out]:w=$(grep -cE "^warning: (opencode|antigravity) is listed in models.allowed" "$T/$CASE/unused.err")"
    echo "used=$(usedclis | tr "\n" ,)"
    echo "used_cards=$(usedclis "$(jq -c ".cards = {\"9\": {reviewer: {model: \"opencode:prov/m-1\"}}}" <<<"$base")" cards | tr "\n" ,)"
    # Calling turnopen() twice emits the unused-CLI warning once, clears CLIS_WARN and wtold when unused CLIs are removed, and warns again if they return.
    machineheld() { :; }; pushturn() { :; }; askjob() { :; }
    serve="" nopack="" pusher="" htold="" wtold="" told="" lim="" base=5 cap=5 ttook=0 rtried=0 atried=0
    : > "$T/$CASE/loop.err"
    turnopen 2>>"$T/$CASE/loop.err"
    turnopen 2>>"$T/$CASE/loop.err"
    echo "loop_w=$(grep -cE "^warning: (opencode|antigravity) is listed in models.allowed" "$T/$CASE/loop.err")"
    echo "loop_nocli=[$nocli]"
    cp "$PACK" "$T/$CASE/pack.orig"
    jq ".models.allowed = {claude: [\"m\"], \"claude-reviewer\": [\"m\"], codex: [\"gpt-a\"]}" "$PACK" > "$T/$CASE/pack.tmp" && mv "$T/$CASE/pack.tmp" "$PACK"
    turnopen 2>>"$T/$CASE/loop.err"
    echo "clear_warn=$([ -z "$CLIS_WARN" ] && [ -z "$wtold" ] && echo empty || echo "[$CLIS_WARN]|[$wtold]")"
    mv "$T/$CASE/pack.orig" "$PACK"
    turnopen 2>>"$T/$CASE/loop.err"
    echo "rewarn_w=$(grep -cE "^warning: (opencode|antigravity) is listed in models.allowed" "$T/$CASE/loop.err")"
  '
  [ "$RC" = 0 ] || fail "t_clisseats7 fx_in failed (exit $RC): $(cat "$T/$CASE/run.out")"
  for want in \
    'jl={"model":"opencode:prov/m-1","effort":"medium","agent":"opencode"}' \
    'ts={"model":"opencode:prov/m-1","effort":"medium","agent":"opencode"}' \
    'ag={"model":"gem-1","effort":"","agent":"antigravity"}' \
    'fail:fix:rc=1:named' 'fail:testFix:rc=1:named' 'fail:judge:rc=1:named' \
    'fail:judgeLight:rc=1:named' 'fail:tests:rc=1:named' \
    'judgeoff:rc=0:out=[]:err=1' 'stale_unset:rc=0:out=[]' 'card9_set:rc=1:named' 'othercard:rc=0' 'doctor_cards=1' \
    'unused:rc=0:out=[]:w=2' 'loop_w=2' 'loop_nocli=[]' 'clear_warn=empty' 'rewarn_w=4' 'used=claude,codex,' 'used_cards=claude,codex,opencode,'; do
    grep -qxF "$want" "$T/$CASE/run.out" || fail "missing '$want' in: $(cat "$T/$CASE/run.out") $(cat "$T/$CASE/unused.err" 2>/dev/null)"
  done
  [ ! -e "$STUB/opencode-ran" ] || fail "clis() ran OpenCode instead of warning only"
}

# Bugs caught: seatready() ignored API proxy and subscription-fallback routes (letting bad kind/baseUrl/role or
# unreadable keys pass until card runtime), seatwait() treated route errors as missing CLIs and waited forever,
# and PROXY_ROLE was not mapped distinctly for builder/fix/testFix/tests vs reviewer/judge/judgeLight.
t_clisroutes() {
  local d=$T/$CASE/rt
  clisetup "[$(issue 7 2026-01-01)]"
  mkdir -p "$d"
  (umask 077; printf 'sk-test\n' > "$d/good.key"); printf 'sk-bad\n' > "$d/bad.key"; chmod 644 "$d/bad.key"
  # shellcheck disable=SC2016 # expanded in the engine shell (fx_in)
  PATH=$(on claude codex opencode) fx_in '
    mkdir -p "${HOST%/*}"
    # Valid keyless proxy and fallback with mode-600 keyFile pass.
    echo "{\"claudeProxy\":{\"kind\":\"proxy\",\"baseUrl\":\"https://px.example.com\",\"keyFile\":\"'"$d"'/good.key\",\"roles\":{\"builder\":\"fallback\",\"reviewer\":\"subscription\"}}}" > "$HOST"
    seatready builder "{\"model\":\"m\",\"effort\":\"medium\",\"agent\":\"claude\"}"; echo "fb_ok=$?"
    # Kind api with no key fails reviewer/judge/judgeLight while builder on subscription passes.
    echo "{\"claudeProxy\":{\"kind\":\"api\",\"baseUrl\":\"https://api.example.com\",\"roles\":{\"builder\":\"subscription\",\"reviewer\":\"proxy\"}}}" > "$HOST"
    seatready builder "{\"model\":\"m\",\"effort\":\"medium\",\"agent\":\"claude\"}"; echo "b_sub=$?"
    seatready tests "{\"model\":\"m\",\"effort\":\"medium\",\"agent\":\"claude\"}"; echo "t_sub=$?"
    out=$(seatready judgeLight "{\"model\":\"m\",\"effort\":\"medium\",\"agent\":\"claude\"}"); echo "jl_api=$?:$(grep -q "no readable key" <<<"$out" && echo nokey || echo "$out")"
    # Mode-644 keyFile on fallback route fails immediately in seatwait (no sleep, no .idle mark).
    echo "{\"codexProxy\":{\"kind\":\"proxy\",\"baseUrl\":\"https://px.example.com\",\"keyFile\":\"'"$d"'/bad.key\",\"roles\":{\"reviewer\":\"fallback\"}}}" > "$HOST"
    : > "$STUB/slept"
    sleep() { echo "$1" >> "$STUB/slept"; }
    out=$(seatwait reviewer "{\"model\":\"gpt-a\",\"effort\":\"medium\",\"agent\":\"codex\"}" "$CARDS/c7" review); rc=$?
    echo "sw_bad=$rc:slept=$(wc -l < "$STUB/slept"):idle=$([ -e "$CARDS/c7.idle" ] && echo 1 || echo 0):$(grep -q "mode 644" <<<"$out" && echo mode || echo "$out")"
    # Invalid role, kind, and baseUrl fail with exit 2.
    echo "{\"opencodeProxy\":{\"kind\":\"proxy\",\"baseUrl\":\"http://localhost:4242\",\"roles\":{\"builder\":\"bogus\"}}}" > "$HOST"
    seatready tests "{\"model\":\"opencode:prov/m-1\",\"effort\":\"medium\",\"agent\":\"opencode\"}" >/dev/null; echo "bad_role=$?"
    echo "{\"claudeProxy\":{\"kind\":\"bogus\",\"baseUrl\":\"https://api.example.com\"}}" > "$HOST"
    seatready builder "{\"model\":\"m\",\"effort\":\"medium\",\"agent\":\"claude\"}" >/dev/null; echo "bad_kind=$?"
    echo "{\"codexProxy\":{\"kind\":\"proxy\",\"baseUrl\":\"ftp://bad.example.com\"}}" > "$HOST"
    seatready reviewer "{\"model\":\"gpt-a\",\"effort\":\"medium\",\"agent\":\"codex\"}" >/dev/null; echo "bad_url=$?"
    # Valid keyless local proxies pass even when keyEnv is set (as setup.sh writes it).
    echo "{\"codexProxy\":{\"kind\":\"proxy\",\"baseUrl\":\"http://127.0.0.1:9/v1\"}}" > "$HOST"
    seatready reviewer "{\"model\":\"gpt-a\",\"effort\":\"medium\",\"agent\":\"codex\"}"; echo "keyless=$?"
    echo "{\"claudeProxy\":{\"kind\":\"proxy\",\"baseUrl\":\"http://127.0.0.1:4000\",\"keyEnv\":\"ANTHROPIC_AUTH_TOKEN\",\"roles\":{\"builder\":\"proxy\",\"reviewer\":\"proxy\"}}}" > "$HOST"
    unset ANTHROPIC_AUTH_TOKEN
    seatready builder "{\"model\":\"m\",\"effort\":\"medium\",\"agent\":\"claude\"}"; echo "keyless_claude_env=$?"
    echo "{\"codexProxy\":{\"kind\":\"proxy\",\"baseUrl\":\"http://127.0.0.1:4000/v1\",\"keyEnv\":\"OPENAI_API_KEY\",\"roles\":{\"reviewer\":\"proxy\"}}}" > "$HOST"
    unset OPENAI_API_KEY
    seatready reviewer "{\"model\":\"gpt-a\",\"effort\":\"medium\",\"agent\":\"codex\"}"; echo "keyless_codex_env=$?"
  '
  [ "$RC" = 0 ] || fail "t_clisroutes fx_in failed (exit $RC): $(cat "$T/$CASE/run.out")"
  for want in fb_ok=0 b_sub=0 t_sub=0 jl_api=2:nokey sw_bad=1:slept=0:idle=0:mode bad_role=2 bad_kind=2 bad_url=2 keyless=0 keyless_claude_env=0 keyless_codex_env=0; do
    grep -qxF "$want" "$T/$CASE/run.out" || fail "missing '$want' in: $(cat "$T/$CASE/run.out")"
  done
  [ ! -e "$STUB/opencode-ran" ] || fail "route validation invoked OpenCode"
}
