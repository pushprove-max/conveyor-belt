#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: the exit-path table of the agent CLIs (helpers/cliredact.sh, .conveyor/rules/cli-adapters.md) run on a
# build session, session() (lib/session.sh), and on a review, review() (lib/review.sh). Each CLI ends on each exit path
# with a bearer token in its words; a step that fails is then blocked with its reason by block() (lib/push.sh), as the
# card's steps do. The token must show in neither the engine's log (what it prints) nor the record (the step's fields,
# the card's lines and the comment on its issue). One case for each step and CLI of the table, as cases run side by side.
# A last case runs a Claude fix session that hits the account's usage limit.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/cliredact.sh"

CE_ISS7=$(issue 7 2026-01-01) && [ -n "$CE_ISS7" ] && CE_ISS7="[$CE_ISS7]" || CE_ISS7=''
CE_ENG_KEY=''
CE_N=0
# ce_freshvis: stamp a fresh private visibility cache for $T/$CASE/origin so privmode() uses it without a stale gh lookup.
ce_freshvis() {
  local og now
  jsonstr og "$T/$CASE/origin"
  TZ=UTC printf -v now '%(%Y-%m-%dT%H:%M:%SZ)T' "$((EPOCHSECONDS - 1))"
  printf '{"repo":%s,"visibility":"private","at":"%s"}\n' "$og" "$now" > "$ST/privacy-visibility.json"
}
# ce_agy <response> <output tokens>: the shared agy stub, which ends a run with a SUCCESS result of that response and
# output token count after its init event.
ce_agy() {
  local r
  [[ $2 =~ ^[0-9]+$ ]] || fail "ce_agy: output token count '$2' is not a whole number"
  jsonstr r "$1"
  # stub: agy is not installed where the tests run, and a real one would call Google's API; it lists gem-1, cleans a
  # conversation, and ends a run with the result above
  printf '%s\n' '#!/usr/bin/env bash' '[ "$1" != models ] || { echo "gem-1                Gem 1"; exit 0; }' '[ "$1" != conversations ] || exit 0' \
    'cat > /dev/null; echo "{\"event\":\"init\",\"conversation_id\":\"cv-1\",\"init\":{\"model\":\"gem-1\"}}"' \
    "echo $(printf %q "{\"event\":\"result\",\"result\":{\"status\":\"SUCCESS\",\"response\":$r,\"num_turns\":1,\"usage\":{\"input_tokens\":30,\"output_tokens\":$2}}}")" \
    > "$STUB/agy.shared" && chmod +x "$STUB/agy.shared"
}
# ce_row <cli> <model|reviewer>: issue 7 open, the seat (the builder's or the reviewer's) on the table's CLI <cli>, and
# that CLI on PATH as a stub that sends each call but its probes (its version, help, models or `conversations clean`)
# to the table's stub of the cell cr_check runs, $T/$CASE/table/bin/<cli>, with the CLI's shared stub as CR_BEFORE, so
# the run does its work and then ends on the cell's exit; the probes go to the shared stub alone.
ce_row() {
  local n=$1 real pack_jq='.tunables.apiPause = 0 | .tunables.live = 60' ctl_jq='.rules.cardusd = 0 | .rules.issueusd = 0'
  CE_N=0
  [ -n "$CE_ISS7" ] || fail "ce_row: issue 7 fixture was not built"
  setup "$CE_ISS7"; mkdir -p "$T/$CASE/cards"
  G=$STUB sandboxstubs
  ce_freshvis || fail "the fresh visibility fixture"
  case $1 in
    # A review's answer on each CLI is one verdict() reads, so a review that ends on exit 0 is one reviewed() takes.
    claude) [ "$2" = model ] || { ctl_jq+=' | .reviewer |= (.cli = "claude" | .model = "claude-opus-5-5")'
      printf '%s\n' '{"type":"result","is_error":false,"result":"VERDICT: GO","usage":{"input_tokens":10,"output_tokens":5}}' > "$STUB/claude-usage"; } ;;
    codex) export CODEX_HOME=$T/$CASE/codex-home; mkdir -p "$CODEX_HOME"; echo 'VERDICT: GO' > "$STUB/codex-answer"
      ctl_jq+=' | .[$k] |= (.cli = "codex" | .model = "cx-1")' ;;
    opencode-v2) n=opencode; echo 'VERDICT: GO' > "$STUB/opencode-answer"; echo 'opencode v2.4.1' > "$STUB/opencode-version"
      ctl_jq+=' | .[$k] |= (.cli = "opencode" | .model = "opencode:p/m")' ;;
    agy) ctl_jq+=' | .[$k] = {cli: "antigravity", model: "gem-1"}'
      ce_agy 'VERDICT: GO' 4 || fail "the agy stub" ;;
    *) fail "ce_row: no CLI $1 in the table" ;;
  esac
  tune "$pack_jq" || fail "the pack for $1"
  jq -c --arg k "$2" "$ctl_jq" "$ST/control.json" > "$STUB/c.new" && mv "$STUB/c.new" "$ST/control.json" || fail "the control record for $1"
  real=$STUB/$n.shared
  # stub: the shared stub stays for the probes and does the work of each run before the cell's stub ends it
  [ -e "$real" ] || mv "$STUB/$n" "$real" || fail "the shared $n stub"
  # stub: sends each run but a probe to the cell's stub, which runs the shared stub's work and then ends on its exit
  printf '#!/usr/bin/env bash\ncase " $* " in *" --version "* | *" --help "* | " models "* | " debug "* | " conversations "*) exec %q "$@" ;; esac\necho "${AGY_CLI_AUTO_COMPACT_OVERRIDE-unset}" > "$STUB/override"\necho "${CLAUDE_CODE_AUTO_COMPACT_WINDOW-unset}" > "$STUB/window"\nprintf "%%s\\n" "$@" > "$STUB/launch"\nCR_BEFORE=%q exec %q "$@"\n' \
    "$real" "$real" "$T/$CASE/table/bin/$1" > "$STUB/$n" && chmod +x "$STUB/$n" || fail "the $n stub"
}
# ce_key <cli> <stdb> <pack> <ctl>: cache key covering CLI, step, paths, env, zyg_stdb eligibility, pack and control record.
ce_key() {
  printf '%s\037%s\037%s\037%s\037%s\037%s\037%s\037%s\037%s\037%s\037%s\037%s\037%s\037%s\037%s\037%s\037%s\037%s\037%s\037%s' \
    "$1" "$CE_STEP" "$R" "$T/$CASE" "$ST" "$PATH" "$2" "${CODEX_HOME:-}" "${XDG_CONFIG_HOME:-}" \
    "${CONVEYOR_STDB_DIRECT:-}" "${CONVEYOR_ZYGOTE:-}" "${CONVEYOR_NOW:-}" "${CONVEYOR_CLAUDEAPPEND:-}" \
    "${CONVEYOR_CLAUDEDYN:-}" "${CONVEYOR_CLAUDESCHEMA:-}" "${CONVEYOR_CLAUDEHEADLESS:-}" \
    "${GH_HOST:-}" "${GH_REPO:-}" "$3" "$4"
}
# ce_ensure <cli>: loads the engine once in the row's shell (reusing zyg_ok/zyg_stdb eligibility) and warms the engine's
# control, seat and host-CLI caches; invalidates and reloads whenever CLI, model, env or pack changes. Restores PWD and
# closes the load-time LOGFD so each cell subshell binds its own real LOGFD to its stderr.
ce_ensure() { # <cli>
  local stdb='' pack='' ctl='' key role=builder oldpwd=$PWD
  case $CE_STEP in review) role=reviewer ;; fix) role=fix ;; esac
  if zyg_ok; then stdb=$(zyg_stdb); else stdb='unset CONVEYOR_STDB_SOCK'; fi
  [ -r "$R/.conveyor/project.json" ] && pack=$(<"$R/.conveyor/project.json") || return 9
  [ -r "$ST/control.json" ] && ctl=$(<"$ST/control.json") || return 9
  key=$(ce_key "$1" "$stdb" "$pack" "$ctl")
  [ "$CE_ENG_KEY" != "$key" ] || return 0
  CE_ENG_KEY=''
  # Reset in-memory engine caches so a CLI, model, env or pack change never reuses stale state.
  unset CTL_K HOST_K SEAT_K SEAT_V READY_H READY_V PACK_K PACK_V
  # records.sh's local declarations expire when this loader returns. usdstop still needs the card cache.
  declare -gA ASKED_K=() ASKED_V=()
  export CONVEYOR_MAIN=$R CONVEYOR_CARDS=$T/$CASE/cards
  eval "$stdb"
  # shellcheck disable=SC1091 # SRC is set by conveyor/tests/lib.sh
  . "$SRC/conveyor.sh" state-dir > /dev/null && eval "$(grep '^\. "\$HERE/lib/' "$SRC/commands/run.sh")" && names || { cd "$oldpwd" || :; return 9; }
  ctlread >/dev/null 2>&1 && seat "$role" >/dev/null 2>&1 && seatready "$role" "${SEAT_V[$role]}" >/dev/null 2>&1 || :
  [ -z "${LOGFD:-}" ] || { exec {LOGFD}>&-; LOGFD=''; }
  cd "$oldpwd" || return 9
  CE_ENG_KEY=$(ce_key "$1" "$stdb" "$pack" "$ctl")
}
# The table's runner (cr_check <runner> <folder> [<cli>]) of the step CE_STEP (build, fix or review): the step on a fresh card
# c<n>-7, on a worktree of main with the card's change staged (a review reviews one, and block() keeps it as a patch and
# so comments on the issue, as on a real card), as the card runs it (session() or review()), blocked with its reason when
# it fails, as the card blocks it (card.sh). Prints the engine's log; writes the record: on exit 0 the step's fields and,
# for a review, the verdict it wrote (verdict(), as reviewed() reads it); on any other exit the card's lines and the
# comment on issue 7. Writes none, saying why, when the step did not end as the cell's exit makes it end.
ce_run() { # <cli> <stub> <record file> <exit>
  local c rec='' l=''
  CE_N=$((${CE_N:-0} + 1)); c=c$CE_N-7; rm -f "$STUB/comments"
  ce_ensure "$1" || { echo "ce_run: the $CE_STEP of $c did not run (exit $?)" >&2; return 1; }
  # A direct fork of the row's loaded engine, with LOGFD bound to this cell's stderr.
  ( exec {LOGFD}>&2
    w=$CONVEYOR_CARDS/$c rc=0
    git -C "$CONVEYOR_MAIN" worktree add -q --detach "$w" && cardsettings "$w.settings" \
      && echo change > "$w/ce.txt" && git -C "$w" add ce.txt || exit 9
    if [ "$CE_STEP" = build ]; then r=$(CONVEYOR_CLAUDEAPPEND=1 session "$w" 'Build the issue.') || rc=$?
    elif [ "$CE_STEP" = fix ]; then r=$(session "$w" 'Fix the findings.' fix fix) || rc=$?
    else r=$(review "$w" 'Review the change.') || rc=$?; fi
    if [ "$rc" = 0 ]; then
      printf '%s\n' "$r" > "$3"
      [ "$CE_STEP" != review ] || echo "verdict $(verdict "$w.review")" >> "$3"
    else
      block "$c" 7 "$w" "$CE_STEP: $r"
    fi ) 2>&1 || { echo "ce_run: the $CE_STEP of $c did not run (exit $?)" >&2; return 1; }
  [ ! -r "$3" ] || rec=$(<"$3")
  if [ "$4" = 0 ]; then
    # Exit 0: the step succeeded with its fields, and a review wrote a verdict reviewed() takes (not none).
    { [[ $rec == *'"input'* ]] && { [ "$CE_STEP" != review ] || { [[ $'\n'$rec$'\n' == *$'\nverdict '* ]] && [[ $'\n'$rec$'\n' != *$'\nverdict none\n'* ]]; }; }; } \
      || { echo "ce_run: the $CE_STEP of $c did not succeed on exit 0: ${rec:0:300}" >&2; : > "$3"; return 1; }
    return 0
  fi
  # Any other exit: the step failed, the card was blocked with its reason, and the reason was posted on issue 7.
  [ ! -s "$3" ] || { echo "ce_run: the $CE_STEP of $c succeeded on exit $4: ${rec:0:300}" >&2; : > "$3"; return 1; }
  jq -c --arg c "$c" 'select(.card == $c)' "$ST/cards.jsonl" > "$3"
  rec=$(<"$3")
  { [[ $rec == *"$CE_STEP: "* ]] && IFS= read -r l < "$STUB/comments" 2>/dev/null && [[ $l == "7 "* ]]; } \
    || { echo "ce_run: no $CE_STEP reason for $c, or no comment on issue 7: ${rec:0:300}; $(head -c 300 "$STUB/comments" 2>/dev/null)" >&2; : > "$3"; return 1; }
  cat "$STUB/comments" >> "$3"
}
t_cliexitcompact() {
  local CE_STEP=review w reason settings
  local -x CLAUDE_CODE_AUTO_COMPACT_WINDOW=500000
  ce_row claude reviewer
  mkdir -p "$T/$CASE/table/bin" && ln -s "$STUB/claude.shared" "$T/$CASE/table/bin/claude" || fail "cannot link the shared Claude stub"
  loop control compact claude cli || fail "cannot leave the limit to Claude"
  ( ce_ensure claude || exit 1
    exec {LOGFD}>&2
    w=$CONVEYOR_CARDS/c1-7
    git -C "$R" worktree add -q --detach "$w" || exit 1
    review "$w" brief || exit 1
    settings=$(awk '/^--settings$/ {getline; print}' "$STUB/launch")
    [ "$(<"$STUB/window")" = unset ] && jq -e '(.env // {}) | has("CLAUDE_CODE_AUTO_COMPACT_WINDOW") | not' <<<"$settings" >/dev/null ||
      { echo "Claude inherited a compact window with cli selected"; exit 1; }
    hostset '.compact.claude = 50' "" || exit 1
    reason=$(review "$w" brief) && exit 1
    [[ $reason == *compact.claude* ]] || { echo "review lost the compact error: $reason"; exit 1; }
    reason=$(CALLSEAT=$(seat reviewer) judgecall "$w" instructions brief) && exit 1
    jq -e '.failed | contains("compact.claude")' <<<"$reason" >/dev/null || { echo "judge lost the compact error: $reason"; exit 1; }
    reason=$(ASKSEAT=reviewer askmodel "$w" 60 low "" question) && exit 1
    [[ $reason == *compact.claude* ]] || { echo "askmodel lost the compact error: $reason"; exit 1; }
  ) || fail "Claude review, judge or short check mishandled compact.claude"
}
# Only ce_table sets the host limits and expected launch arguments.
ce_compactrun() {
  ce_run "$@" || return 1
  [ "$4" = 0 ] || return 0
  case $1 in
    claude)
      local settings
      settings=$(awk '/^--settings$/ {getline; print}' "$STUB/launch")
      if [ "$CE_STEP" = review ]; then
        jq -e '.env.CLAUDE_CODE_AUTO_COMPACT_WINDOW == "350000"' <<<"$settings" >/dev/null
      else
        jq -e '.env.CLAUDE_CODE_AUTO_COMPACT_WINDOW == "350000" and .hooks.PreToolUse[0] and .env.CLAUDE_CODE_PROMPT_CACHE_TTL' "$settings" >/dev/null
      fi ;;
    codex)
      [ "$(awk '/^model_auto_compact_token_limit=/ {print}' "$STUB/launch")" = "$expected" ] ;;
    agy) [ "$(<"$STUB/override")" = "$expected" ] ;;
  esac || { echo "ce_compactrun: $CE_STEP on $1 lost the host compact limit or other settings" >&2; : > "$3"; return 1; }
}
# ce_table <build|fix|review> <cli>: the table's row of <cli>, each exit path run on the step.
ce_table() {
  local e CE_STEP=$1 expected=unset
  local -x AGY_CLI_AUTO_COMPACT_OVERRIDE=500000
  if [ "$1" != review ]; then ce_row "$2" model; else ce_row "$2" reviewer; fi
  case $2 in
    claude|codex)
      loop control compact claude 350000 || fail "cannot set the Claude limit"
      if [ "$2" = codex ]; then
        case $1 in
          build) expected=model_auto_compact_token_limit=240000 ;;
          fix) expected=''; loop control compact codex cli || fail "cannot leave the limit to Codex" ;;
          review) expected=model_auto_compact_token_limit=450000; loop control compact codex 450000 || fail "cannot set the Codex limit" ;;
        esac
      fi ;;
    agy)
      case $1 in
        build) expected=600000; loop control compact antigravity "$expected" || fail "cannot set the agy limit" ;;
        fix) loop control compact antigravity cli || fail "cannot leave the limit to agy" ;;
      esac ;;
  esac
  # cr_check fails a cell whose stub did not run; a step may run it more than once (OpenCode tries a failed build again).
  e=$(cr_check ce_compactrun "$T/$CASE/table" "$2" 2>&1) || fail "the $1 on $2: $(tr '\n' ' ' <<<"$e")"
}

# Bug: a build session that ended on an exit path but success (a failure, the timeout, SIGTERM or a crash after its
# stream) put the CLI's raw stderr, with its bearer token, in the block reason (session1()), so in the card's line and
# the comment on its issue. A case for each CLI of the table.
t_cliexitclaude() { ce_table build claude; }
t_cliexitcodex() { ce_table build codex; }
t_cliexitopencodev2() { ce_table build opencode-v2; }
t_cliexitagy() { ce_table build agy; }

# A fix must keep CLI secrets out of its log and record on every exit.
t_cliexitfixclaude() { ce_table fix claude; }
t_cliexitfixcodex() { ce_table fix codex; }
t_cliexitfixopencodev2() { ce_table fix opencode-v2; }
t_cliexitfixagy() { ce_table fix agy; }

# The 60-character cut grouped different CLI errors with the same opening words.
t_repeatsession() {
  local prefix='fix: session failed (exit 1): The provider could not complete the request'
  . "$SRC/lib/repeats.sh"
  [ "$(repeatsig "$prefix (403)")" != "$(repeatsig "$prefix (404)")" ] || fail "different provider errors counted together"
}

# Use the shared Codex stub's event stream and exit in place of a table cell.
ce_codex() {
  local CE_STEP=build
  ce_row codex model
  mkdir -p "$T/$CASE/table/bin"
  ln -s "$STUB/codex.shared" "$T/$CASE/table/bin/codex"
  printf '%s\n' "$1" > "$STUB/codex-rc"
  cat > "$STUB/codex-usage"
  ce_run codex '' "$T/$CASE/record" "$1" || fail "Codex session on exit $1"
}

# A hardware key challenge disappeared behind exit 1. Keep the last error on the first line, redacted and bounded.
t_cliexitkey() {
  local pad
  printf -v pad '%300s' ''
  ce_codex 1 <<EOF
{"type":"turn.completed","usage":{"input_tokens":100,"output_tokens":7}}
{"type":"error","message":"Please sign in again"}
{"type":"turn.failed","error":{"message":"Sign in with a hardware key.\nBearer hidden ${pad// /x.}"}}
EOF
  jq -e 'select(.step == "blocked") | (.reason | split("\n")[0]) as $r
    | ($r | startswith("build: session failed (exit 1): Sign in with a hardware key. Bearer [left out] "))
      and ($r | length == ("build: session failed (exit 1): " | length) + 300) and (.spent.start == null)' "$ST/cards.jsonl" >/dev/null \
    || fail "hardware key block: $(tail -1 "$ST/cards.jsonl")"
}

# A failed refresh after logout missed the sign-in pause and the one return on resume.
t_cliexitrefresh() {
  ce_codex 1 <<'EOF'
{"type":"turn.failed","error":{"message":"Your access token could not be refreshed because you have since logged out or signed in to another account. Please sign in again."}}
EOF
  jq -e 'select(.step == "blocked") | .spent.start.signin and (.reason | startswith("build: the Codex sign-in was refused"))' "$ST/cards.jsonl" >/dev/null \
    && jq -e '.mode == "pause" and .signin != null' "$ST/control.json" >/dev/null || fail "no sign-in pause: $(tail -1 "$ST/cards.jsonl")"
  loop control resume && loop control resume || fail "resume after Codex refused the sign-in"
  jq -se '[.[] | select(.issue == 7 and .step == "blocked")] | length == 1' "$ST/retried.jsonl" >/dev/null \
    && jq -se 'all(.issue != 7)' "$ST/cards.jsonl" >/dev/null || fail "resume did not put issue 7 back once"
}

# An answer quoting the provider must not pause a successful session.
t_cliexitanswer() {
  ce_codex 0 <<'EOF'
{"type":"item.completed","item":{"type":"agent_message","text":"Please sign in again"}}
{"type":"turn.completed","usage":{"input_tokens":100,"output_tokens":7}}
EOF
  jq -e '.signin == null and .mode != "pause"' "$ST/control.json" >/dev/null || fail "Codex answer paused the loop"
}

# The table's runner of the build whose exit 0 ends with no output (0 output tokens, no reply, no change: session1()'s
# nout, retried by apitries()): ce_run's, as on a failed exit (the step blocks, posting its reason), and the reason
# names the model call that returned no output, with the CLI as the engine names it and its exit, after the 5 tries.
ce_nooutrun() { # <cli> <stub> <record file> <exit>
  local a=${1%-v[12]}; [ "$a" != agy ] || a=antigravity
  ce_run "$1" "$2" "$3" 1 || return 1
  grep -qF "build: the model call returned no output ($a, exit 0, 0 output tokens, no reply) at each of 5 tries" "$3" \
    || { echo "ce_nooutrun: the build on $1 that returned no output did not block with that reason: $(head -c 300 "$3")" >&2; : > "$3"; return 1; }
}
# ce_noout <cli>: the table's row of <cli> at its exit 0 alone, the CLI's shared stub answering in that CLI's shape with
# no reply and 0 output tokens, and changing nothing.
ce_noout() {
  # shellcheck disable=SC2034 # CR_CODES: the table's columns, read by cr_check (helpers/cliredact.sh): exit 0 alone here
  local e CE_STEP=build CR_CODES=0
  ce_row "$1" model
  case $1 in
    claude) : > "$STUB/build"; printf '%s\n' '{"type":"result","is_error":false,"result":"","usage":{"input_tokens":10,"cache_creation_input_tokens":0,"cache_read_input_tokens":0,"output_tokens":0}}' > "$STUB/claude-usage" ;;
    codex) echo '{"type":"turn.completed","usage":{"input_tokens":100,"cached_input_tokens":60,"output_tokens":0}}' > "$STUB/codex-usage" ;;
    opencode-v2) : > "$STUB/opencode-answer"; echo '{"input":100,"output":0,"reasoning":0,"cache":{"read":0,"write":0}}' > "$STUB/opencode-usage" ;;
    agy) ce_agy '' 0 || fail "the agy stub" ;;
  esac
  e=$(cr_check ce_nooutrun "$T/$CASE/table" "$1" 2>&1) || fail "the build on $1 that returned no output: $(tr '\n' ' ' <<<"$e")"
}
# Issue 2701. Bug it catches: a build whose CLI exited 0 at once with 0 output tokens and no reply (no model turn ran)
# was taken for a session that chose to do nothing, and its reason hid that the model call returned nothing; and the
# reason of the new end must not show the CLI's words, with their bearer token. A case for each CLI of the table.
t_cliexitnooutclaude() { ce_noout claude; }
t_cliexitnooutcodex() { ce_noout codex; }
t_cliexitnooutopencodev2() { ce_noout opencode-v2; }
t_cliexitnooutagy() { ce_noout agy; }
# Bug: a build the model API refused with a 429 at each of 5 tries (apitries(), lib/session.sh) put the API's words
# under its reason with no cliwords(), so a bearer token in them went to the card's line and the comment on its issue.
# The table's 401 ends a try at once and never reaches that reason. A case for each CLI of the table.
# ce_apirun: ce_run's, and on exit 1 the reason is the fifth refusal's, so a build that stopped at the first 429 with
# the ordinary failure (redacted, so the token checks pass) fails the cell.
ce_apirun() { # <cli> <stub> <record file> <exit>
  ce_run "$@" || return 1
  [ "$4" != 1 ] || grep -qF 'build: the model API refused (429) at each of 5 tries' "$3" \
    || { echo "ce_apirun: the build on $1 refused with a 429 (exit 1) did not block with the reason of the fifth try: $(head -c 300 "$3")" >&2; : > "$3"; return 1; }
}
ce_api() { # <cli>
  local e CE_STEP=build
  ce_row "$1" model
  e=$(CR_STATUS=429 cr_check ce_apirun "$T/$CASE/table" "$1" 2>&1) || fail "the build on $1 refused with a 429: $(tr '\n' ' ' <<<"$e")"
}
t_cliexitapiclaude() { ce_api claude; }
t_cliexitapicodex() { ce_api codex; }
t_cliexitapiopencodev2() { ce_api opencode-v2; }
t_cliexitapiagy() { ce_api agy; }
# Bug (#4732): a 429 that agy names on its AGY_ERROR line alone, with no reset time, was not tried again. Its reason now
# holds that line, whose token must not show. Only agy writes one, so this case has one row.
t_cliexitapiagyerror() {
  local e CE_STEP=build
  ce_row agy model
  e=$(cr_payload() { jq -cn --arg m "$CR_MARK" '{status: "RESOURCE_EXHAUSTED", error_code: 429, short_error: $m}' | sed 's/^/AGY_ERROR: /'; }
    cr_check ce_apirun "$T/$CASE/table" agy 2>&1) || fail "the build on agy refused on its AGY_ERROR line: $(tr '\n' ' ' <<<"$e")"
}
# Bug: a Claude review (claudereview()) or an agy review (antigravityreview(), lib/agy.sh) that failed put the CLI's
# raw stderr, with its bearer token, in its reason, so in the card's line and the comment on its issue. A case for each
# CLI of the table, as each has a review of its own.
t_cliexitrevclaude() { ce_table review claude; }
t_cliexitrevcodex() { ce_table review codex; }
t_cliexitrevopencodev2() { ce_table review opencode-v2; }
t_cliexitrevagy() { ce_table review agy; }

# Bug: a Claude fix session that hit the account's usage limit ended on exit 1 with the result "You've hit your weekly
# limit · resets ..." (the CLI's rate_limit error, no "API Error: 429" in its words), which APIERROR (lib/session.sh)
# did not read as a refusal: the card blocked at once with "fix: session failed (exit 1)". Now a confirmed Claude
# subscription limit must record claude:<name> in account-state.json (mode 0600), wait for that reset on retry, and
# leave project-wide APIERR/APIRESET unset so unrelated CLIs keep running.
t_cliexitlimitclaude() {
  local d
  setup '[]'; ce_freshvis || fail "the fresh visibility fixture"
  G=$STUB sandboxstubs
  tune '.tunables.apiPause = 0.02 | .tunables.live = 60'
  jq -c '.rules.cardusd = 0 | .rules.issueusd = 0' "$ST/control.json" > "$STUB/c.new" && mv "$STUB/c.new" "$ST/control.json"
  fx_wt : b.txt one; echo '{}' > "$FXWT.settings"
  d=$(TZ=America/New_York date -d '+2 days' '+%b %-d') # d: a reset two days ahead, so the try must wait for it, not its backoff
  jq -cn --arg d "$d" '{type: "result", subtype: "success", is_error: true, num_turns: 23, result: "You'"'"'ve hit your weekly limit · resets \($d), 1am (America/New_York)"}' > "$STUB/limit.json"
  # The first session prints the limit's result and ends on exit 1, as Claude Code does; the next one ends well.
  echo '[ -e "$STUB/limited" ] || { : > "$STUB/limited"; cat "$STUB/limit.json"; exit 1; }' > "$STUB/build"
  # sleep: a virtual clock. In the retry's backoff, check apifresh is false BEFORE simulating another card's ordinary 429
  # via apimark 0; apimark 0 must not alter account-state.json or shorten Claude's reset. apihold() clears account-state.json so try 2 runs immediately.
  local clock='sleep() { local q0=false; if [ "${FUNCNAME[1]}" = apirun ]; then apifresh && q0=true || :; apimark 0; elif [ "${FUNCNAME[1]}" != apihold ]; then clocked "$@"; return; fi
    jq -cn --arg f "${FUNCNAME[1]}" --arg s "$1" --slurpfile st "$ACCTSTATE" --argjson q "$q0" --argjson ac "$(acctfresh claude "" && echo true || echo false)" "{f: \$f, s: (\$s | tonumber), st: \$st[0], q: \$q, ac: \$ac}" >> "$STUB/waits"
    [ "${FUNCNAME[1]}" != apihold ] || { rm -f "$ACCTSTATE"; echo 0 > "$APIERR"; }; }; clocked() { command sleep "$@"; }; ' # sleep: the virtual clock above; any other wait is the engine's own, passed on
  fx_in "$clock"'ctlread >/dev/null 2>&1 && seat fix >/dev/null 2>&1 && seatready fix "${SEAT_V[fix]}" >/dev/null 2>&1 || :; session "$FXWT" "Fix the findings." fix fix; echo "rc=$?"; [ ! -e "$ACCTSTATE" ] || stat -c %a "$ACCTSTATE"'
  [ "$(wc -l < "$STUB/sessions")" = 2 ] && grep -qx 'rc=0' "$T/$CASE/run.out" \
    || fail "a fix session that hit the usage limit was not run again: $(wc -l < "$STUB/sessions") sessions, $(cat "$T/$CASE/run.out")"
  # The waits: backoff (with apifresh false before apimark 0), then apihold() waiting > 1 day on account-state.json["claude:"].
  jq -se 'length == 2 and .[0].f == "apirun" and (.[0].q | not) and .[0].ac and (.[0].st["claude:"].why == "limit")
    and .[1].f == "apihold" and .[1].s > 86400 and .[1].ac
    and (.[1].st["claude:"].until - now > 86400)' "$STUB/waits" >/dev/null \
    || fail "a fix session that hit a weekly limit two days from its reset did not wait on account-state.json: $(cat "$STUB/waits" 2>&1) $(cat "$T/$CASE/run.out")"
  [ ! -e "$ST/apireset" ] || fail "a confirmed Claude subscription limit wrote project-wide APIRESET: $(cat "$ST/apireset")"
}
# Issue 3184. Bug it catches: a fix session the model API refused (429) at each of its 5 tries blocked with no start
# of its seat in its spent (apitries() dropped it), so no check session (startagain(), lib/issues.sh) ever put the card
# back: an outage longer than the tries left each card it met blocked until the owner retried it. The spent the
# session leaves is the one block() records; turncards gives it to startagain() as that card's blocked line, an hour
# old, and the check session on the fix seat starts, so the issue is retried once.
t_cliexitapiback() {
  setup '[]'; ce_freshvis || fail "the fresh visibility fixture"
  G=$STUB sandboxstubs
  tune '.tunables.apiPause = 0.02 | .tunables.live = 60'
  jq -c '.rules.cardusd = 0 | .rules.issueusd = 0' "$ST/control.json" > "$STUB/c.new" && mv "$STUB/c.new" "$ST/control.json"
  fx_wt : b.txt one; echo '{}' > "$FXWT.settings"
  printf '%s\n' '{"type":"result","subtype":"success","is_error":true,"num_turns":1,"result":"API Error: 429 {\"type\":\"error\",\"error\":{\"type\":\"rate_limit_error\"}}"}' > "$STUB/r429.json"
  echo 'cat "$STUB/r429.json"; exit 1' > "$STUB/build"
  # shellcheck disable=SC2016 # expanded in the engine shell
  local clock='sleep() { case ${FUNCNAME[1]} in apirun | apihold) echo 0 > "$APIERR" ;; *) command sleep "$@" ;; esac; }; ' # sleep: a virtual clock, no real wait in the backoff or the queue's hold; any other wait is the engine's own
  # shellcheck disable=SC2016 # expanded in the engine shell
  fx_in "$clock"'ctlread >/dev/null 2>&1 && seat fix >/dev/null 2>&1 && seatready fix "${SEAT_V[fix]}" >/dev/null 2>&1 || :; session "$FXWT" "Fix the findings." fix fix > "$T/$CASE/reason"; echo "rc=$?"; cp "$FXWT.spent" "$T/$CASE/spent"
    turncards() { jq -c --slurpfile s "$T/$CASE/spent" -n "{card: \"c1-7\", issue: 7, step: \"blocked\", time: (now - 3600 | todate), spent: \$s[0]}"; }
    startcheck() { printf "%s\n" "$1" >> "$T/$CASE/checks"; }; retry() { echo "retried $1"; }
    startagain "[{\"number\": 7}]"'
  [ "$(wc -l < "$STUB/sessions")" = 5 ] && grep -q '^the model API refused (429) at each of 5 tries' "$T/$CASE/reason" \
    || fail "the fix session refused with a 429 did not block at its fifth try: $(wc -l < "$STUB/sessions") sessions, $(cat "$T/$CASE/reason" "$T/$CASE/run.out" 2>&1)"
  jq -e '.start.seat == "fix"' "$T/$CASE/spent" > /dev/null 2>&1 && grep -qx 'retried 7' "$T/$CASE/run.out" && [ "$(wc -l < "$T/$CASE/checks")" = 1 ] \
    || fail "a card blocked by a fix the API refused at each try was not put back once a check session on the fix seat started: spent $(cat "$T/$CASE/spent" 2>&1), checks $(cat "$T/$CASE/checks" 2>&1), $(cat "$T/$CASE/run.out")"
}
# Bug: two cards' refusals at the same time, one a usage limit, each read APIERR before the other wrote it, and the
# later write (an ordinary 429's) dropped the reset, so the queue went on into the limit. What must stay true: apimark()
# reads, takes the max and writes under APIERR's lock. The weak point: the first writer (the reset's) has read the file
# and not yet written it. mv holds it there and starts the other writer (apimark 0, as apitries() of another card calls
# it), and lets it go once that one waits at the lock (flock: marks `blocked`, signals `at`, then waits) or, with no
# lock, has read the old file (its own mv signals `at` and waits for the first's write, `firstdone`). Each wait is an
# event barrier (ev_signal, ev_wait), not a poll. 7>&-: the other writer keeps no copy of the first's lock. Without the
# lock the second write is last and its queue mark, five pauses ahead, is the one kept. The hook acts on the write of
# APIERR alone (the reset's own file, APIRESET, which an ordinary 429 never writes, passes through).
t_cliexitlimitlock() {
  local r
  setup '[]'; r=$(($(date +%s) + 2 * 86400))
  fx_in 'flock() { command flock -n "$@" || { : > "$STUB/blocked"; ev_signal at; command flock "$@"; }; }
    mv() { [ "${*: -1}" = "$APIERR" ] || { command mv "$@"; return; }; case $who in
      first) ( who=second; apimark 0 ) 7>&- & ev_wait at || return 1 ;;
      second) [ -e "$STUB/blocked" ] || { ev_signal at; ev_wait firstdone; } || return 1 ;;
    esac; command mv "$@" || return
    case $who in first) [ -e "$STUB/blocked" ] || ev_signal firstdone ;; second) ev_signal seconddone ;; esac; }
    who=first apimark '"$r"'; ev_wait seconddone; cat "$APIERR" "$APIRESET"'
  [ -e "$STUB/blocked" ] && [ "$(jq -sc '[.[0] >= '"$r"', .[1]]' "$T/$CASE/run.out" 2>/dev/null)" = "[true,$r]" ] \
    || fail "an ordinary 429 written at the same time as a usage limit's reset ($r) dropped the reset, or did not wait at the lock: $(cat "$T/$CASE/run.out")"
}
# Bug: a card still on the engine before the reset was kept (turnrestart() adopts such cards) wrote its ordinary 429 as
# one number over APIERR, its mv dropping the usage limit's reset another card had marked (apimark()): the queue and a
# retry went on into the limit once that 429's short mark passed. The old write here is a mark already passed.
t_cliexitlimitold() {
  local r
  setup '[]'; r=$(($(date +%s) + 2 * 86400))
  fx_in 'apimark '"$r"'; echo "$(($(date +%s) - 1))" > "$APIERR.old" && mv -f "$APIERR.old" "$APIERR" || exit 3
    apifresh && echo "queue held"; sleep() { echo "retry waits $1"; exit 0; }; apihold "$T/$CASE/wt" fix "" 1; echo "retry not held"'
  grep -qx 'queue held' "$T/$CASE/run.out" && jq -Rne 'any(inputs | capture("^retry waits (?<s>[0-9.]+)$").s | tonumber; . > 86400)' "$T/$CASE/run.out" > /dev/null 2>&1 \
    || fail "an old engine's one-number APIERR write ended the wait for a reset two days ahead: $(cat "$T/$CASE/run.out")"
}
# Bug: the wait for a reset (apihold()) wrote the live record with no model, effort or CLI over the one of the step's
# refused try (apitries()), so the Card Inspector lost them (lmodelnow(), pylib/snapshot/track.py) until the next try.
t_cliexitholdmodel() {
  setup '[]'
  fx_in 'w=$T/$CASE/wt; jq -cn "{step: \"fix\", model: \"m\", effort: \"high\", seatCli: \"claude\", treeCpuAt: \"5\", turns: 3}" > "$w.live" || exit 3
    apimark "$(($(date +%s) + 600))"; sleep() { cp "$w.live" "$T/$CASE/live.wait"; exit 0; }; apihold "$w" fix "" 1'
  jq -e '[.model, .effort, .seatCli, .treeCpuAt, .turns] == ["m", "high", "claude", "5", 0] and (.action | startswith("waiting: "))' "$T/$CASE/live.wait" > /dev/null 2>&1 \
    || fail "the live record in the wait for a reset lost the step's model, effort or CLI: $(cat "$T/$CASE/live.wait" "$T/$CASE/run.out" 2>&1)"
}
# Bug: on Dec 31 a reset of "Jan 2" read as Jan 2 of the year that ends, a time long past, so the try did not wait for
# it (limitreset()). date: a clock fixed at Dec 31, the real date command for each time it is asked to read.
t_cliexitlimityear() {
  local want
  setup '[]'; want=$(date -d 'TZ="America/New_York" 2027-01-02 06:00' +%s)
  fx_in 'date() { case $1 in -d) command date "$@" ;; *) command date -d @1798718400 "$@" ;; esac; }
    limitreset "You'"'"'ve hit your weekly limit · resets Jan 2, 6am (America/New_York)"'
  [ "$(tail -n 1 "$T/$CASE/run.out")" = "$want" ] || fail "on Dec 31, a reset of Jan 2 was not read as next year's ($want): $(cat "$T/$CASE/run.out")"
}

# Runner for `conveyor.sh clis _worker` (lib/cliupdateapply.sh): runs the table's stub as updateCmd for each CLI and
# exit code, recording cli-update-history.jsonl and cli-update.json into <record file>.
ce_cu_run() { # <cli> <stub> <record file> <exit>
  local c=$1 stub=$2 recf=$3 xrc=$4 cli_id=$1 bin=$1 oldv='1.0.0' newv='1.1.0'
  case $c in
    claude) oldv='2.1.334'; newv='2.1.340' ;;
    codex) oldv='0.1.0'; newv='0.2.0' ;;
    opencode-v2) cli_id=opencode; bin=opencode; oldv='2.4.0'; newv='2.5.0' ;;
    agy) cli_id=antigravity; bin=agy; oldv='1.6.1'; newv='1.6.2' ;;
  esac
  local d=$T/$CASE/cu mach=$T/$CASE/cfg/conveyor/machine jf
  rm -rf "$mach"; mkdir -p "$d/bin" "$mach" "$T/$CASE/cache/conveyor"
  printf '%s\n' "$oldv" > "$d/ver"
  # stub: stand-in CLI on effective PATH for post-update version check, smoke check, and hostclis refresh
  cat > "$d/bin/$bin" <<EOF
#!/usr/bin/env bash
case "\${1:-} \${2:-}" in
  "--version ") cat "$d/ver"; exit 0 ;;
  "--help ") printf '%s\n' '-p --output-format --resume --input-format --json-schema --conversation exec run'; exit 0 ;;
  "exec --help") printf 'resume --sandbox\n'; exit 0 ;;
  "run --help") printf '%s\n' '--format --session --standalone --archived'; exit 0 ;;
  "debug models") printf '{"models":[{"slug":"gpt-stub","visibility":"list"}]}\n'; exit 0 ;;
  "models ") printf 'prov/stub-1\n'; exit 0 ;;
esac
exit 0
EOF
  chmod +x "$d/bin/$bin"
  # stub: bumps version file before cr_check's stub emits its error payload and exits with <exit>
  printf '#!/usr/bin/env bash\nprintf "%%s\\n" %q > %q\n' "$newv" "$d/ver" > "$d/bump" && chmod +x "$d/bump"
  jf=$(mktemp "$mach/job.XXXXXX")
  jq -cn --arg jid "cu-test-$c-$xrc" --arg cli "$cli_id" --arg bin "$bin" --arg p "$d/bin/$bin" \
    --arg fv "$oldv" --arg ep "$d/bin:$PATH" --arg s "$stub" \
    '{jobId: $jid, cli: $cli, bin: $bin, path: $p, realPath: $p, fromVersion: $fv, method: "native",
      prefix: "", package: "", brewName: "", brewKind: "", effPath: $ep, pathSource: "caller",
      expectedLatest: "", forced: true, startedAt: "2026-12-23T00:00:00Z", updateCmd: [$s, "update"], updateEnv: []}' > "$jf"
  ( export XDG_CONFIG_HOME=$T/$CASE/cfg XDG_CACHE_HOME=$T/$CASE/cache CONVEYOR_MAIN=$R CR_BEFORE=$d/bump
    bash "$SRC/conveyor.sh" clis _worker "$jf" ) || :
  [ -s "$mach/cli-update-history.jsonl" ] && [ -s "$mach/cli-update.json" ] \
    || { echo "ce_cu_run: missing history or state for $c exit $xrc" >&2; : > "$recf"; return 1; }
  if [ "$xrc" = 0 ]; then
    jq -e '.state == "done" and .smokeOk == true' "$mach/cli-update.json" >/dev/null 2>&1 \
      || { echo "ce_cu_run: $c exit 0 did not finish done with smokeOk: $(cat "$mach/cli-update.json")" >&2; : > "$recf"; return 1; }
  else
    jq -e '.state == "failed" and (.error | type == "string" and length > 0)' "$mach/cli-update.json" >/dev/null 2>&1 \
      || { echo "ce_cu_run: $c exit $xrc did not record failed state: $(cat "$mach/cli-update.json")" >&2; : > "$recf"; return 1; }
  fi
  cat "$mach/cli-update-history.jsonl" "$mach/cli-update.json" > "$recf"
}
ce_cu() { # <cli>
  local e
  setup '[]'
  e=$(cr_check ce_cu_run "$T/$CASE/table" "$1" 2>&1) || fail "cliupdate worker on $1: $(tr '\n' ' ' <<<"$e")"
}
# Bug (E12): cu_worker() records CLI output in cli-update-history.jsonl, so every CLI and exit path must redact tokens.
t_cliexitcuclaude() { ce_cu claude; }
t_cliexitcucodex() { ce_cu codex; }
t_cliexitcuopencodev2() { ce_cu opencode-v2; }
t_cliexitcuagy() { ce_cu agy; }
