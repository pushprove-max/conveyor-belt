# SPDX-License-Identifier: Apache-2.0
# The seats on the Antigravity CLI: the CLI antigravity, whose command is agy (CLIBIN, lib/paths.sh). Its run
# (agyexec()), the builder's session (agyrun()), the read-only run of a review, a judge call, a test action or an ask
# (agyro()), the review (antigravityreview()) and judge call (agyjudge()) on it, its reader (AGYREAD) and answer
# (AGYANSWER), the line of one `control stop` ended (agystopped(), AGYSTEPS), the check it starts with (agyready()), the reason of a session that failed (agyfailed()) and doctor's
# check of its sign-in (agysignin()). Sourced by lib/session.sh.
# AGYUSE: the jq function agyuse, an agy usage object ({input_tokens, output_tokens, cache_read_tokens}) in the usage
# form of a line. agy reports input_tokens in two shapes: with the cache reads in it (input_tokens >= cache_read_tokens),
# so these are taken off it, or without them (cache_read_tokens > input_tokens), so it is all fresh input. And agysum,
# a list of agyuse objects summed. And agydone, of an event of its output, the usage object of a step that ended
# (step_update, state DONE), else nothing: the one selector of watch() (lib/session.sh), AGYREAD, AGYSTEPS and
# claudelast()'s context read (lib/claudelast.sh), so they count the same steps. agytotal() uses agysum for the
# conversation total kept for the next resume.
AGYUSE='def agyuse: ((.cache_read_tokens | numbers) // 0) as $r | ((.input_tokens | numbers) // 0) as $i | {input: (if $i >= $r then $i - $r else $i end), write: 0, write1h: 0, read: $r, output: ((.output_tokens | numbers) // 0)}; def agysum: {input: (map(.input) | add), write: 0, write1h: 0, read: (map(.read) | add), output: (map(.output) | add)}; def agydone: select(.event == "step_update") | .step_update | objects | select(.state == "DONE") | .usage | objects;'
# AGYREAD: the fields of an agy session's line, from its output (agyread.jq), as OPENCODEREAD gives an OpenCode one's.
# shellcheck disable=SC2034 # read by session1() in lib/session.sh, which sources this file
AGYREAD=$AGYUSE$(<"$CODE/jq/agyread.jq")
# AGYSTEPS: the usage of an agy session or review whose result gives no whole usage (agystopped(), below), from its output: the usage of each step that ended (state DONE), summed as watch() sums it, in AGYREAD's form ({tokens,
# usage}); nothing when no step that ended gives a usage.
AGYSTEPS=$AGYUSE'[inputs | fromjson? // empty | objects | agydone | agyuse]
  | select(length > 0) | agysum | {tokens: {claude: (.input + .output)}, usage: .}'
# The fields of the stopped line (stopped(), lib/session.sh) of an agy build, fix or rebase (its output <worktree>.out)
# or review (<worktree>.events) that `control stop` ended, on the model and effort given, its seconds those given: its
# usage as AGYREAD reads it (its result's, else, stopped before its result, its steps' sum), else, a result with no
# whole usage, AGYSTEPS's. Prints nothing when neither can be read (the
# caller names it unread). Fails, printing nothing, for another step (a test: the .out is the build's), or when the output's first event is not agy's ({event, <its name>:
# {...}}): a Claude, Codex or OpenCode one's, or none.
agystopped() { # <worktree> <build|fix|rebase|review> <model> <effort> <seconds>
  local o=$1.out f u; case $2 in build | fix | rebase) ;; review) o=$1.events ;; *) return 1 ;; esac # a test step's .out is the build's, read already
  jq -Rne 'first(inputs | fromjson? | objects) | .event | strings' "$o" >/dev/null 2>&1 || return 1
  f=$(jq -cRn --arg m "$3" --arg e "$4" --argjson s "$5" --argjson agyb "$(agybaseof "$o")" "$AGYREAD" "$o" 2>/dev/null | tail -n 1 | jq -c 'del(.ok)' 2>/dev/null) || f=''
  [ -z "$f" ] || ! jq -e '.usage == null' <<<"$f" >/dev/null 2>&1 || ! u=$(jq -cRne "$AGYSTEPS" "$o" 2>/dev/null) || f=$(jq -c --argjson u "$u" 'del(.unread) + $u' <<<"$f")
  printf '%s\n' "$f"
}
# The last result and its text. With an empty response, use the agent's words since the previous result.
AGYRESP='reduce (inputs | fromjson? | objects) as $e ({text: ""};
  if $e.event == "step_update" and $e.step_update?.step_type? == "agent_response"
    then .text += ($e.step_update.text_delta | strings // "")
  elif $e.event == "result" then .answer = ($e.result | objects |
    {structured_output, result: (.response | strings // "" | sub("\\s+$"; ""))})
    | if .answer.result == "" then .answer.result = (.text | sub("\\s+$"; "")) else . end | .text = ""
  else . end) | .answer | objects'
AGYANSWER=$AGYRESP' | .result | select(. != "")'
# A planner turn's answer on agy (planfinish(), lib/planrun.sh): unlike AGYRESP (which clears earlier text on each
# result and falls back only when result.response is empty), accumulate agent_response text_delta chunks across the
# turn (separating distinct step_index values with a newline when needed) so plan/issues blocks emitted in an earlier
# step survive a short wrap-up in result.response, without duplicating text when both match.
# shellcheck disable=SC2034 # read by planfinish() in lib/planrun.sh
AGYPLAN='reduce (inputs | fromjson? | objects) as $e ({text: "", step: null, res: ""};
  if $e.event == "step_update" and $e.step_update?.step_type? == "agent_response" then
    ($e.step_update.text_delta | strings // "") as $d
    | ($e.step_update.step_index) as $i
    | if $d == "" then .
      else .text += (if .text != "" and $i != null and .step != null and $i != .step
        and (.text | endswith("\n") | not) and ($d | startswith("\n") | not) then "\n" else "" end) + $d
        | .step = (if $i != null then $i else .step end)
      end
  elif $e.event == "result" then
    .res = ($e.result.response? | strings // "" | sub("\\s+$"; ""))
  else . end)
| (.text | sub("\\s+$"; "")) as $stream
| .res as $res
| if $stream != "" and ($res == "" or ($stream | contains($res)) or ($stream | length) > ($res | length))
  then $stream else $res end'
# The effort suffix of an Antigravity model name (minimal, low, medium, high, xhigh or max), or fails when it has none.
# Single source of the effort-suffix rule for agyexec(), askmodel() (lib/askmodel.sh), and lanes/research.sh.
agyeffortsuffix() { # <model>
  [[ ${1:-} =~ .+-(minimal|low|medium|high|xhigh|max)$ ]] && printf '%s\n' "${BASH_REMATCH[1]}"
}
# One agy run, headless (agy -p), in the folder it is called in: the prompt on stdin, given to agy as one user message
# of stream-JSON input (stdin then ends, so agy ends after that turn), with an empty -p prompt, as agy refuses a prompt
# of words with stream-JSON input and takes the next flag for the prompt when -p has no value, its events as stream-JSON lines on stdout, on
# the model, at the effort when one is given and does not conflict with an effort suffix on the model name (else agy's default for the model), then the flags given after it. Slash
# commands are off, and its settings (AGYSETTINGS) ask nothing of a user: in print mode nobody answers. Its time limit
# (--print-timeout) is the one given, under which timeout also ends it, as it ends the other CLIs: a tool call that
# would ask for a permission can stall agy's print mode with no output and no end. The guards run before each of its
# tool calls: the hooks file agyready() wrote in that folder. A prompt over AGYPROMPTMAX bytes (agy 1.6.1 cuts a
# stream-JSON user message at 191,583 bytes) is written whole to <folder>.in/prompt.md beside the run's folder, passed
# with --add-dir, and agy gets a short message telling it to read that file first; traps remove <folder>.in when agy
# ends, on success, failure or signal.
AGYSETTINGS='{"artifactReviewPolicy":"always-proceed","notifications":false,"showTips":false,"showFeedbackSurvey":false,"historySize":0}'
AGYPROMPTMAX=180000
agyexec() { # <time limit, in seconds> <model, or empty for agy's own (agysignin())> [effort] [flag ...]
  local m e=() mo=() t=$1 s tmp len in='' p='' rc flag strip=0
  [ -z "$2" ] || mo=(--model "$2")
  if [ -n "${3:-}" ] && ! { s=$(agyeffortsuffix "$2") && [ "$s" != "$3" ]; }; then
    e=(--effort "$3")
  fi
  shift $(($# < 3 ? $# : 3))
  clifallback antigravity || exit 1
  unset CONVEYOR_AGY_FORM
  for flag in "$@"; do [ "$flag" != --json-schema ] || export CONVEYOR_AGY_FORM=1; done
  tmp=$(mktemp) || exit 1
  # Read stdin verbatim and strip at most one trailing newline added by <<< (avoids jq 1.8's -Rs multibyte bug).
  cat > "$tmp" || { rm -f "$tmp"; exit 1; }
  len=$(wc -c < "$tmp") || { rm -f "$tmp"; exit 1; }
  len=${len//[[:space:]]/}
  if [ "$len" -gt 0 ] && [ "$(tail -c 1 "$tmp" | od -An -tx1 | tr -d ' \n')" = 0a ]; then
    len=$((len - 1)); strip=1
  fi
  if [ "$len" -gt "$AGYPROMPTMAX" ]; then
    in=$(pwd -P).in || { rm -f "$tmp"; exit 1; }
    rm -rf "$in" && mkdir "$in" || { rm -rf "$tmp" "$in"; exit 1; }
    if [ "$strip" = 1 ]; then
      head -c "$len" "$tmp" > "$in/prompt.md" && rm -f "$tmp" || { rm -rf "$tmp" "$in"; exit 1; }
    else
      mv -f "$tmp" "$in/prompt.md" || { rm -rf "$tmp" "$in"; exit 1; }
    fi
    m=$(jq -cn --arg f "$in/prompt.md" --arg n "$len" \
      '{event: "user", message: {content: "Your full instructions are in \($f) (\($n) bytes, too long to send here). Read all of that file first, in parts if needed, then do exactly what it says."}}') \
      || { rm -rf "$in"; exit 1; }
    # No exec: the traps remove .in when agy ends, on success, failure or signal.
    trap 'rm -rf "$in"' EXIT
    trap 'trap "" TERM; [ -z "$p" ] || kill -TERM "$p" 2>/dev/null; wait "$p" 2>/dev/null; rm -rf "$in"; exit 143' TERM
    trap 'trap "" INT; [ -z "$p" ] || kill -INT "$p" 2>/dev/null; wait "$p" 2>/dev/null; rm -rf "$in"; exit 130' INT
    "${KEEP[@]}" timeout --kill-after=30 "$t" agy -p '' --input-format stream-json --output-format stream-json \
      --disable-slash-commands --settings "$AGYSETTINGS" --print-timeout "${t}s" "${mo[@]}" "${e[@]}" --add-dir "$in" "$@" <<<"$m" &
    p=$!
    wait "$p"; rc=$?
    rm -rf "$in"
    trap - EXIT TERM INT
    exit "$rc"
  fi
  m=$(jq -nc --rawfile x "$tmp" '{event: "user", message: {content: ($x | sub("\n$"; ""))}}'); rc=$?
  rm -f "$tmp"
  [ "$rc" = 0 ] || exit 1
  exec "${KEEP[@]}" timeout --kill-after=30 "$t" agy -p '' --input-format stream-json --output-format stream-json \
    --disable-slash-commands --settings "$AGYSETTINGS" --print-timeout "${t}s" "${mo[@]}" "${e[@]}" "$@" <<<"$m"
}
# One agy build, fix or rebase session (builder(), lib/session.sh), run as a Claude one is: in the worktree, its
# events in <worktree>.out, under the step's time limit, buildTimeout, with the card's guards (agyready()). agy's own
# permission prompts are off (--dangerously-skip-permissions): the guard hook decides each tool call. Makes
# <worktree>.shots.d first and passes it and ${HOST%/*}/machine (shots.lock, commands/shots.sh) via --add-dir so
# `conveyor.sh shots` can write them. Given a
# conversation id (session1(): a warm fix's, fixresume(), or a stalled or refused build's, resumeid(), in
# lib/claudelast.sh), it resumes that conversation (--conversation <id>).
agyrun() { # <worktree> <prompt> <model> [effort] [conversation id to resume]
  local c=() m=${HOST%/*}/machine
  [ -z "${5:-}" ] || c=(--conversation "$5")
  mkdir -p "$1.shots.d" || return 1
  export CLAUDE_PROJECT_DIR=$1
  agyexec "$BUILD_TIMEOUT" "$3" "${4:-}" --dangerously-skip-permissions --add-dir "$1.shots.d" --add-dir "$m" "${c[@]}" <<<"$2" > "$1.out" 2> "$1.err" 8>&-
}
# One agy run, a review's, a judge call's, a test action's or an ask's (askmodel(), lib/askmodel.sh), read-only, as ocrun()
# (lib/review.sh) runs an OpenCode one: in <folder>, under REVIEW_TIMEOUT, its prompt on stdin and its events on
# stdout, the flags given after the effort passed on to agy (a review's and a judge's --add-dir <folder>.rv). The
# caller has written its read-only hooks file first (agyready <folder> readonly): every call but a read, a search or a
# listing in <folder> or <folder>.rv (noshell()), a read_file or view_file of <folder>.in/prompt.md when neither is a
# symbolic link (promptfile(), agy/guard.mjs), or a search command the guard screens (readcmd(), agy/guard.mjs), is
# refused. agy runs its commands in its sandbox (--sandbox), with the plugin's bin/ first on PATH when ast-grep is
# installed (sgbindir()), as reviewtools() (lib/review.sh) gives a Claude review REVIEW_BIN, for cb-ast. Each
# caller runs it in a subshell: the cd and PATH stay there.
agyro() { # <folder> <model> <effort> [flag ...]
  local b
  ! b=$(sgbindir) || export PATH="$b:$PATH"
  cd "$1" && reviewwords && agyexec "$REVIEW_TIMEOUT" "$2" "$3" --sandbox "${@:4}"
}
# The plugin's bin/ (cb-ast), when its bin/ast-grep runs (ast-grep is installed); fails when not. The one check of it
# for agy's PATH and words (agyro(), agysay()), a review's and judge's PATH (reviewbin()), a build session's PATH
# (builder(), lib/session.sh) and the brief's searches (briefsgbin()).
sgbindir() { local b=${HERE%/*}/bin; [ -n "${HERE:-}" ] && "$b/ast-grep" --version >/dev/null 2>&1 && echo "$b"; }
# What an agy review or judge is told of its shell (noshell()'s <shell>): the searches its read-only guard lets through
# (readcmd(), agy/guard.mjs), with or without ast-grep, and cb-ast run among them only with bin/ast-grep running (bin/
# on agyro()'s PATH).
agysay() {
  local sg=''
  ! sgbindir >/dev/null || sg=", or cb-ast, a read-only ast-grep: cb-ast run -p '<pattern>' -l <language> [<path>...]"
  echo "Your shell runs one read-only search a call, with no chain or pipe: rg, grep, find, ls, git diff (with --cached or two revisions), show, log or grep$sg. It refuses every other command"
}
# An agy session starts only with every guard in place, else it prints why and fails: agy on PATH, node for the guard
# hook, the guard hook and what it runs (AGY_GUARD, agy/mcp.mjs, ../opencode/screen.mjs and guard.sh) and, for a
# builder, the card's settings file and the Stop hook agy/stop.sh.
# It then writes the worktree's .agents/hooks.json, the workspace hooks file agy reads: one PreToolUse hook on every
# tool, the guard hook on the card's settings (agy/guard.mjs), and one Stop hook, the lint check before the session
# ends (agy/stop.sh, which runs lintstop.sh). git's exclude file for the repository (read by every
# worktree of it, as deps() in lib/push.sh uses it) names that file once, so it is never part of the change; a project
# that tracks its own .agents/hooks.json starts no agy session, as the guard's file would replace it.
# With readonly (a review, a judge call, a test action or an ask: agyro()), the hook is the guard's read-only one,
# which needs no settings file, with no Stop hook (it changes nothing to lint), and a folder that is no git worktree (an ask's scratch folder) has no exclude file.
# With --settings <file> (the research lane), the hook runs agy/guard.mjs against that settings file with no Stop hook.
agyready() { # <worktree> [readonly [refused tool file] | --settings <settings file>]
  local g=${AGY_GUARD%/*}/../opencode x c s='' ro=${2:-}
  command -v agy >/dev/null || { echo "agy is not on PATH, for the Antigravity model"; return 1; }
  command -v node >/dev/null || { echo "node is not on PATH, for the agy guard hook: an agy session would run without the command guards, so it does not start"; return 1; }
  [ -f "$AGY_GUARD" ] && [ -f "${AGY_GUARD%/*}/mcp.mjs" ] && [ -f "$g/screen.mjs" ] && [ -x "$g/guard.sh" ] \
    || { echo "the agy guard hook $AGY_GUARD (or mcp.mjs, opencode/screen.mjs or opencode/guard.sh beside it) is missing: an agy session would run without the command guards, so it does not start"; return 1; }
  case $ro in
    readonly)
      c="node $(sq "$AGY_GUARD") --readonly $(sq "$1")"
      [ -z "${3:-}" ] || c+=" $(sq "$3")" ;;
    --settings)
      [ -n "${3:-}" ] && [ -s "$3" ] || { echo "the agy settings file ${3:-(none)} is missing: an agy session would run without the command guards, so it does not start"; return 1; }
      c="node $(sq "$AGY_GUARD") $(sq "$3") $(sq "$1")" ;;
    '')
      [ -s "$1.settings" ] || { echo "the card's settings file $1.settings is missing: an agy session would run without the command guards, so it does not start"; return 1; }
      [ -f "${AGY_GUARD%/*}/stop.sh" ] || { echo "the agy Stop hook ${AGY_GUARD%/*}/stop.sh is missing: an agy session would end without its lint check, so it does not start"; return 1; }
      c="node $(sq "$AGY_GUARD") $(sq "$1.settings") $(sq "$1")" s="bash $(sq "${AGY_GUARD%/*}/stop.sh") $(sq "$1")" ;;
    *)
      echo "agyready: unknown mode $ro"
      return 1 ;;
  esac
  ! git -C "$1" ls-files --error-unmatch -- .agents/hooks.json >/dev/null 2>&1 \
    || { echo "the project tracks its own .agents/hooks.json, which the agy guard hook's file would replace: an agy session would run without the command guards, so it does not start"; return 1; }
  if [ "$ro" != readonly ] || git -C "$1" rev-parse --git-dir >/dev/null 2>&1; then
    x=$(git -C "$1" rev-parse --path-format=absolute --git-path info/exclude) && mkdir -p "${x%/*}" \
      && { grep -qxF /.agents/hooks.json "$x" 2>/dev/null || { { [ ! -s "$x" ] || [ -z "$(tail -c 1 "$x")" ] || echo >> "$x"; } && echo /.agents/hooks.json >> "$x"; }; } \
      || { echo "git's exclude file for $1 could not name .agents/hooks.json: an agy session would add it to the change, so it does not start"; return 1; }
  fi
  # A symlinked .agents folder or hooks file would send the write out of the worktree: refused, never followed.
  [ ! -L "$1/.agents" ] && [ ! -L "$1/.agents/hooks.json" ] \
    || { echo "$1/.agents or its hooks.json is a symbolic link, so the agy hooks file would be written outside the worktree: an agy session would run without the command guards, so it does not start"; return 1; }
  mkdir -p "$1/.agents" && jq -n --arg c "$c" --arg s "$s" \
      '{"conveyor-card-guard": ({PreToolUse: [{matcher: "*", hooks: [{type: "command", command: $c, timeout: 600}]}]}
        + if $s == "" then {} else {Stop: [{type: "command", command: $s, timeout: 180}]} end)}' > "$1/.agents/hooks.json" \
    || { echo "the agy hooks file $1/.agents/hooks.json could not be written: an agy session would run without the command guards, so it does not start"; return 1; }
}
# One agy review, called by review() (lib/review.sh) and ending as it does, run as opencodereview() runs an OpenCode
# one: the same prompt, with its shell said by agysay() (noshell()) and no copy of AGENTS.md (agy reads the worktree's by itself), the
# same answer file and spent file, its fields AGYREAD's, its answer the result's response or, if empty, the agent's text (AGYANSWER), read only
# when the result says it succeeded. It runs read-only (agyro()), with <worktree>.rv added to its folders; should a
# write get through all the same, the worktree is put back to the change review() was given.
antigravityreview() { # <worktree> <brief> <instructions> <model> <effort>
  local rc sec f s p no='' kn='' refused=''
  s=$(agyready "$1" readonly "$1.rv/refused") || { echo "the reviewer is the Antigravity model $4, and its session cannot start: $s; or set another reviewer (conveyor.sh control reviewer)"; return 1; }
  serenaargs "$1" review antigravity # Serena by the rule Serena (lib/serena.sh): its .agents/mcp_config.json and SERENA_SAY
  p=$(noshell "$1" "$2" "$3$SERENA_SAY" "$(agysay)" noagents) || { echo "$p"; return 1; }
  sec=$SECONDS
  (agyro "$1" "$4" "$5" --add-dir "$1.rv" <<<"$(rulesfirst "$1" "$p" "$2")" > "$1.events" 2> "$1.err" 8>&-) &
  watch $! "$1.events" "$1.live" review "$4" antigravity "$5" antigravity; rc=$?; sec=$((SECONDS - sec))
  [ ! -s "$1.rv/refused" ] || refused=", the guard refused the tool $(<"$1.rv/refused")"
  rm -rf "$1.rv"; agyidkeep "$1" "$1.events" # its conversation, which tidy() cleans (lib/claudelast.sh)
  git -C "$1" restore -q --worktree -- . && git -C "$1" clean -fdq || { echo "the worktree could not be put back after the review"; return 1; }
  f=$(jq -cRn --arg m "$4" --arg e "$5" --argjson s "$sec" "$AGYREAD" "$1.events" 2>/dev/null | tail -n 1)
  jq -e 'objects | has("ok")' <<<"$f" >/dev/null 2>&1 \
    || f=$(jq -cn --arg m "$4" --arg e "$5" --argjson s "$sec" '{model: $m, effort: $e, sec: $s, unread: "the review output could not be read", ok: false}')
  f=$(routed "$f" antigravity)
  if [ $rc = 0 ] && [ "$(jq -r .ok <<<"$f")" = true ] && jq -Rrn "$AGYANSWER" "$1.events" > "$1.review.new" 2>/dev/null && [ -s "$1.review.new" ] && mv -f "$1.review.new" "$1.review"; then
    jq -e 'has("tokens")' <<<"$f" >/dev/null && jq -c 'del(.ok)' <<<"$f" && return 0
    # One that reported no token usage, or failed (below), keeps its events and err as a failed OpenCode review's are (reviewkeep()).
    kn=$(reviewkeep "$1" ""); s="review reported no token usage$kn"; [ "$(verdict "$1.review")" != none ] || no=2
  else
    kn=$(reviewkeep "$1" ""); s="review failed ($(exitsaid "$rc" "$REVIEW_TIMEOUT"))$kn"$'\n'"$(cliwords "$(tail -n 60 "$1.err")")"
    jq -Rrn "$AGYANSWER" "$1.events" > "$1.review.new" 2>/dev/null
    [ "$(verdict "$1.review.new")" != none ] || no=2; fi
  # A review that never began its work, and wrote no verdict (no: 2), says why (nostart()).
  if [ "$no" = 2 ] && nostart "$rc" "$f" "$1.events" "$1.err" antigravity "$4" reviewer "" "$1"; then
    if proxyfallback antigravity; then retryreview antigravityreview "$kn" "$sec" "$@"; return; fi
    signinstop review; s=$(nostartkept "$kn"); f=$(jq -c --argjson s "$NOSTART_START" '. + {start: $s}' <<<"$f")
  fi
  jq -c '{step: "review"} + del(.ok)' <<<"$f" > "$1.spent"
  [ ! -e "$1.stalled" ] || { s="stalled at review: no progress since $(<"$1.stalled")$kn"; no=2; }
  echo "$s$refused"; return "${no:-1}"
}
# One agy judge call, judgecall()'s (lib/review.sh), run as an agy review is (agyro(), with --add-dir), with the staged change a file
# given to it alone: its answer in <worktree>.judge, and judgecall1()'s rc, sec and f set (its fields, as judgecall()
# prints them). One that cannot start prints judgecall()'s failed line and fails. The review's judge and its replay
# get schema/judge.schema.json (--json-schema), as a Claude judge does: the structured_output of the last result
# becomes the lines judged() reads (jq/judgelines.jq), and with none, or no decision line from it, the answer is the
# result's response or the agent's text (AGYRESP).
agyjudge() { # <worktree> <instructions> <the brief and the findings> <model> <effort>
  local p js=() jl refused=''
  jqran jl judgelines.jq || { jq -cn '{failed: "the judge'\''s reading of its answer (jq/judgelines.jq) could not be read at this loop'\''s commit"}'; return 1; } # the file of the loop's commit, which fits its HEALSONE (lib/paths.sh)
  p=$(agyready "$1" readonly "$1.rv/refused") || { jq -cn --arg m "$4" --arg r "$p" '{model: $m, failed: "the judge is the Antigravity model \($m), and its session cannot start: \($r)"}'; return 1; }
  [[ ${CALLSTEP:-review} != @(review|replay) ]] || { p=$(<"$CODE/schema/judge.schema.json") && js=(--json-schema "${p//$'\n'/}"); } \
    || { jq -cn '{failed: "the answer form of the judge (schema/judge.schema.json) could not be read"}'; return 1; }
  rm -rf "$1.rv"; mkdir "$1.rv" && git -C "$1" diff --cached > "$1.rv/staged.diff" || { jq -cn '{failed: "the staged change could not be written for the judge"}'; return 1; }
  serenaargs "$1" "$([ "${CALLSTEP:-review}" != review ] || echo judge)" antigravity # Serena for a card's judge, by the rule Serena (lib/serena.sh)
  # Told of the file of the staged change only when the message does not hold it whole (judgediffsay(), lib/judgerun.sh).
  p=$2$SERENA_SAY; [ -z "${JUDGEINLINE:-}" ] || p+=$'\n\n'"$(agysay)."; p+=$(judgediffsay "$1" "$(agysay)")
  (agyro "$1" "$4" "$5" --add-dir "$1.rv" "${js[@]}" <<<"$(rulesfirst "$1" "$p" "$3")" > "$1.judge.events" 2> "$1.judge.err" 8>&-); rc=$?; sec=$((SECONDS - sec))
  [ ! -s "$1.rv/refused" ] || refused=$(<"$1.rv/refused")
  rm -rf "$1.rv"
  # A card's judge call (review, fix or build) keeps its conversation for tidy() to clean; a replay's or sort's
  # folder is no card worktree, and tidy() never runs on it.
  [[ ${CALLSTEP:-review} != @(review|fix|build) ]] || agyidkeep "$1" "$1.judge.events"
  f=$(jq -cRn --arg m "$4" --arg e "$5" --argjson s "$sec" "$AGYREAD" "$1.judge.events" 2>/dev/null | tail -n 1)
  [ $rc != 0 ] || { [ "$(jq -r .ok <<<"$f" 2>/dev/null)" = true ] \
    && jq -Rrn "$AGYRESP"' | '"$HEALSONE$jl"' | select(. != "")' \
      "$1.judge.events" > "$1.judge" 2>/dev/null; } || rc=1
  git -C "$1" restore -q --worktree -- . && git -C "$1" clean -fdq || rc=1
  [ -n "$f" ] || f='{}'
  f=$(jq -c --arg refused "$refused" '{model, effort, sec, tokens, usage, stats, unread, refused: ($refused | select(. != "") // null)} | if .stats then .stats.models = [.model] else . end | del(.[] | nulls)' <<<"$f" 2>/dev/null)
  return 0
}
# The first line of the reason of an agy session that ended with an exit that is not 0 (session1() adds what the
# shell said and the stderr's last 60 lines below it). One ended at the step's time limit (timeout's exit 124, or
# agy's own words for its --print-timeout) says so, naming agy.
agyfailed() { # <exit> <worktree> <last error>
  if [ "$1" = 124 ] || tail -n 20 "$2.err" 2>/dev/null | grep -Eqi 'print.?timeout'; then
    printf 'agy ended at the step time limit, buildTimeout (%ss), with no answer (%s): in print mode agy can stall with no output on a tool call that asks for a permission\n' \
      "$BUILD_TIMEOUT" "$(exitsaid "$1" "$BUILD_TIMEOUT")"
  else printf 'agy session failed (%s)%s\n' "$(exitsaid "$1" "$BUILD_TIMEOUT")" "${3:+: $3}"; fi
}
# doctor's check of agy's sign-in, when agy is on PATH: a Gemini API key (agy's settings file sets modelProvider gemini,
# and GEMINI_API_KEY is set: either alone does nothing), else the cached sign-in of an interactive agy session. agy
# keeps that one in the system keyring, which no file shows, so one headless call asks, on agy's own model, read-only
# as an ask runs (agyready <folder> readonly, then agyro()): one that says its sign-in is missing names the command
# that signs in, and one whose hooks file could not be written is a warning that the sign-in was not checked. With modelProvider gemini and no GEMINI_API_KEY, agy runs
# on no sign-in at all (it reports the key not set), so that is missing, with the command that sets the key; no call
# is made. Prints one ok, missing or warning line; fails on missing.
agysignin() {
  local s=$HOME/.gemini/antigravity-cli/settings.json d o rc
  if jq -e '.modelProvider == "gemini"' "$s" >/dev/null 2>&1; then
    [ -n "${GEMINI_API_KEY:-}" ] || {
      echo "missing: a Gemini API key for antigravity (agy): modelProvider is gemini in $s, and GEMINI_API_KEY is not set; fix: export GEMINI_API_KEY=<your Gemini API key> in the environment Conveyor runs in"; return 1; }
    echo "ok: antigravity (agy), signed in with the Gemini API key (GEMINI_API_KEY, and modelProvider gemini in $s)"; return 0
  fi
  d=$(mktemp -d) || { echo "warning: antigravity (agy): its sign-in was not checked (no folder for its call)"; return 0; }
  o=$(agyready "$d" readonly) || { rm -rf "$d"; echo "warning: antigravity (agy): its sign-in was not checked (its read-only call could not be prepared: $o)"; return 0; }
  echo "conveyor: asking agy one question to check its sign-in (up to 60 s)..." >&2
  o=$(REVIEW_TIMEOUT=60 agyro "$d" "" "" <<<"Reply with the one word OK." 2>&1 8>&-); rc=$?
  rm -rf "$d"
  if [ "$rc" = 0 ]; then echo "ok: antigravity (agy), signed in"
  elif grep -Eqi "$LOGINSAID" <<<"$o"; then
    echo "missing: a sign-in for antigravity (agy): it has no cached credentials and no Gemini API key; fix: run agy in a terminal and sign in, or set modelProvider gemini in $s and GEMINI_API_KEY"; return 1
  else echo "warning: antigravity (agy) did not answer a call to check its sign-in ($(exitsaid "$rc" 60)): $(cliwords "$o" | tail -n 1)"; fi
}
# doctor's warnings, while a seat runs on antigravity, about agy's global config in ~/.gemini/config: its MCP servers
# (mcp_config.json, each one not set disabled), hooks (hooks.json) and plugins (plugins/) load into every agy session
# Conveyor starts, beside the guard hooks and the MCP file Conveyor writes for that session. One warning line each.
# mcp_config.json is read only in the shape {"mcpServers": {<name>: {..., "disabled": <true or false>}}}: a file of
# any other shape is a warning that says its servers were not read.
agyglobal() {
  local d=$HOME/.gemini/config n
  if [ -e "$d/mcp_config.json" ]; then
    if n=$(jq -er '(.mcpServers // {}) as $s | if ($s | type) == "object" and all($s[]; type == "object" and ((.disabled // false) | type) == "boolean")
        then [$s | to_entries[] | select(.value.disabled != true) | .key] | join(", ") else error("shape") end' "$d/mcp_config.json" 2>/dev/null); then
      [ -z "$n" ] || echo "warning: antigravity (agy) loads the MCP servers $n of $d/mcp_config.json into every session Conveyor starts; fix: set \"disabled\": true for each one, or move the file away"
    else echo "warning: antigravity (agy) reads $d/mcp_config.json, which is not JSON in the shape {\"mcpServers\": {<name>: {...}}}, so its MCP servers were not checked; fix: correct the file, or move it away"; fi
  fi
  [ ! -e "$d/hooks.json" ] || echo "warning: antigravity (agy) runs the hooks of $d/hooks.json in every session Conveyor starts, beside the card guards; fix: move the file away"
  [ ! -e "$d/plugins" ] || echo "warning: antigravity (agy) loads the plugins of $d/plugins/ into every session Conveyor starts; fix: move the folder away"
  return 0
}
