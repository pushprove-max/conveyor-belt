#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# Engine cases: the check session a card blocked before its OpenCode session began its work gets before it is put back
# (startnow(), startagain()), on the seat its issue runs on; and the main-red fix cards startagain() puts back.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/opencode.sh" # ocsetup()
. "$(dirname "${BASH_SOURCE[0]}")/helpers/agy.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/sigurg.sh" # sigurg_wrap()

# A refused build lost its scratch files on resume, or left them behind after the step.
t_octempresume() {
  ocwarm
  cat > "$STUB/oc-1" <<'EOF'
[ "$TMPDIR" = "$PWD.tmp" ] && echo kept > "$TMPDIR/first" || exit 2
if [ "$OSTYPE" = linux-gnu ]; then
  [ /tmp -ef "$TMPDIR" ] && echo private > /tmp/direct || exit 3
  [ -d "${CONVEYOR_TEST_POOL#*:}" ] || exit 4
  echo 3500 > "$CONVEYOR_GUARD_STATE/c7-ses_1.testsec" || exit 5
fi
echo '{"type":"step_finish","sessionID":"ses_1","part":{"tokens":{"input":1,"output":1}}}'
echo '{"type":"error","error":{"type":"provider.rate-limit","message":"Too Many Requests","status":429}}'
exit 1
EOF
  cat > "$STUB/oc-2" <<'EOF'
[[ " $* " == *" --session ses_1 "* ]] && [ "$(cat "$TMPDIR/first")" = kept ] || exit 2
if [ "$OSTYPE" = linux-gnu ]; then [ "$(cat /tmp/direct)" = private ] || exit 3; fi
touch "$STUB/resumed"
EOF
  # A private ledger reset the CPU budget at the end of the build.
  fx_in 'if ! p_darwin; then
    budget=$(mktemp -d "${TMPDIR:-/tmp}/conveyor-budget.XXXXXXXX") || exit 1
    export CONVEYOR_GUARD_STATE=$budget
  fi
  session "$FXWT" brief
  rc=$?
  if ! p_darwin; then
    [ "$(cat "$budget/c7-ses_1.testsec")" = 3500 ] || rc=1
    rm -rf -- "$budget" || exit 1
  fi
  exit "$rc"'
  [ "$RC" = 0 ] && [ -f "$STUB/resumed" ] && [ ! -e "$FXWT.tmp" ] && [ ! -L "$FXWT.tmp.pid" ] \
    || fail "the build lost its files on resume or left them after it ended: $(cat "$T/$CASE/run.out" "$FXWT.err")"
}

# A killed review filled /tmp across restarts. A sweep must leave unrelated folders alone.
t_octempkill() {
  ocwarm
  echo '[]' > "$STUB/issues.json"
  mkdir "$FXWT.other.tmp" && touch "$FXWT.other.tmp/keep" || fail "unrelated folder"
  cat > "$STUB/oc-1" <<'EOF'
[ "$TMPDIR" = "$PWD.tmp" ] && touch "$TMPDIR/review" || exit 2
if [ "$OSTYPE" = linux-gnu ]; then [ /tmp -ef "$TMPDIR" ] && touch /tmp/direct || exit 3; fi
mkdir "$TMPDIR/locked" && touch "$TMPDIR/locked/file" && chmod a-w "$TMPDIR/locked" || exit 4
EOF
  # A stale forwarded socket used to prevent the review from starting.
  fx_in 'export SSH_AUTH_SOCK=/tmp/gone-$BASHPID/agent
  killedreview() {
    (ocrun "$FXWT" opencode:prov/mod-1 "" <<<brief) || return 1
    sessionsweep && [ -f "$FXWT.tmp/review" ] && kill -KILL "$owner"
  }
  (owner=$BASHPID; apitries "$FXWT" review "$FXWT.events" killedreview)'
  [ "$RC" = 137 ] && [ -f "$FXWT.tmp/review" ] && { p_darwin || [ -f "$FXWT.tmp/direct" ]; } \
    || fail "the killed review did not leave both writes: $(cat "$T/$CASE/run.out")"
  # A second kill between removing a folder and its marker must not block restart.
  ln -s "$(readlink "$FXWT.tmp.pid")" "$FXWT.gone.tmp.pid" || fail "leftover marker"
  # loop: only a new loop start proves it reaps the killed review without a card to run.
  loop run > "$STUB/restart" 2>&1 || fail "restart failed: $(cat "$STUB/restart")"
  [ ! -e "$FXWT.tmp" ] && [ ! -L "$FXWT.tmp.pid" ] && [ ! -L "$FXWT.gone.tmp.pid" ] && [ -f "$FXWT.other.tmp/keep" ] \
    || fail "restart left the review's files or removed an unrelated file"
}

# An OpenCode review stopped on a login error even with a reviewer fallback. The retry must record its route.
t_ocreviewfallback() {
  ocwarm
  mkdir -p "$XDG_CONFIG_HOME/conveyor"
  echo '{"opencodeProxy":{"baseUrl":"http://localhost:4242","roles":{"builder":"subscription","reviewer":"fallback"}}}' > "$XDG_CONFIG_HOME/conveyor/host.json"
  echo 'echo "login expired" >&2; exit 1' > "$STUB/oc-1"
  fx_in 'PROXY_ROLE=reviewer opencodereview "$FXWT" brief instructions opencode:prov/mod-1 ""'
  [ "$RC" = 0 ] && [ "$(wc -l < "$STUB/oc-calls")" = 2 ] && jq -e '.route == "proxy"' "$T/$CASE/run.out" >/dev/null \
    || fail "OpenCode review did not retry on its own route: $(cat "$T/$CASE/run.out")"
}

# askmodel discarded the login error on stderr and never retried an OpenCode ask.
t_ocaskfallback() {
  ocsetup
  mkdir -p "$XDG_CONFIG_HOME/conveyor/keys"
  (umask 077; echo oc-key > "$XDG_CONFIG_HOME/conveyor/keys/opencode.key")
  unset OPENCODE_API_KEY
  cat > "$STUB/oc-cmd" <<'EOF'
[ "${OPENCODE_API_KEY:-}" = oc-key ] || { echo "login expired" >&2; exit 1; }
echo '{"type":"text","part":{"type":"text","text":"Done."}}'
EOF
  fx_in 'd=$T/$CASE/ask; mkdir "$d" && askmodel "$d" 60 "" "" question && cat "$d/answer"'
  [ "$RC" = 0 ] && grep -qx 'Done\.' "$T/$CASE/run.out" || fail "OpenCode ask lost the login error: $(cat "$T/$CASE/run.out")"
}

# The builder cleared its provider settings along with inherited OpenCode config before launch.
t_ocbuilderproxy() {
  ocsetup
  mkdir -p "$XDG_CONFIG_HOME/conveyor"
  echo '{"opencodeProxy":{"kind":"proxy","baseUrl":"http://localhost:4242","roles":{"builder":"proxy"}}}' > "$XDG_CONFIG_HOME/conveyor/host.json"
  cat > "$STUB/oc-cmd" <<'EOF'
# Host worktrees have neither tool used by the mockup comparison.
[ -f "$CONVEYOR_ENGINE/conveyor.sh" ] && [ -f "$CONVEYOR_ENGINE/../.claude/scripts/mockup-diff.mjs" ] || exit 1
printf '%s\n' "$OPENCODE_CONFIG_CONTENT"
EOF
  fx_in '
    buildersandbox() { KEEP=(); }
    w=$CONVEYOR_CARDS/c7
    mkdir -p "$w" && cardsettings "$w.settings" && ocready "$w" && (builder "$w" task opencode:prov/mod-1 "" "" opencode)'
  local w=$T/$CASE/cards/c7
  [ "$RC" = 0 ] && jq -se '.[0].provider.prov.options | .baseURL == "http://localhost:4242" and .apiKey == "{env:OPENCODE_API_KEY}"' "$w.out" >/dev/null \
    || fail "OpenCode builder lost its proxy URL or API key reference: $(cat "$T/$CASE/run.out" "$w.err")"
}

# A failed login used to stop both CLIs. Check the actual retry, its provider and its key, including
# that a keyless proxy never gets the direct API key and that a readable key never reaches either CLI.
t_cliloginfallback() {
  ocsetup; agystub
  local d=$XDG_CONFIG_HOME/conveyor
  mkdir -p "$d/keys"
  unset GEMINI_API_KEY GOOGLE_GEMINI_BASE_URL OPENCODE_API_KEY
  cat > "$STUB/agy-cmd" <<'EOF'
echo "agy ${GEMINI_API_KEY:-login} ${GOOGLE_GEMINI_BASE_URL:-direct}" >> "$STUB/routes"
[ -n "${GEMINI_API_KEY:-}" ] || { echo '{"event":"result","result":{"status":"ERROR","error":"login expired"}}'; exit 1; }
grep -A1 '^--settings$' "$STUB/agy-args" | tail -1 | jq -e '.modelProvider == "gemini"'
EOF
  cat > "$STUB/oc-cmd" <<'EOF'
echo "oc ${OPENCODE_API_KEY:-login} $(jq -r '.provider.prov.options.baseURL // "direct"' <<<"$OPENCODE_CONFIG_CONTENT")" >> "$STUB/routes"
[ -n "${OPENCODE_API_KEY:-}" ] || { echo '{"type":"error","error":{"message":"unauthorized"}}'; exit 1; }
jq -e '.provider.prov.options.apiKey == "{env:OPENCODE_API_KEY}" and .permission["*"] == "deny"' <<<"$OPENCODE_CONFIG_CONTENT"
EOF
  echo gem-key > "$d/keys/antigravity.key"; echo oc-key > "$d/keys/opencode.key"
  chmod 644 "$d"/keys/*.key
  fx_in '
    a="{\"cli\":\"antigravity\",\"model\":\"gem-1\",\"account\":\"\"}"
    o="{\"cli\":\"opencode\",\"model\":\"opencode:prov/mod-1\",\"account\":\"\"}"
    if startcheck "$a" || startcheck "$o"; then exit 1; fi
    chmod 600 "${HOST%/*}"/keys/*.key
    startcheck "$a" && startcheck "$o" || exit 2
    echo "{\"antigravityProxy\":{\"kind\":\"proxy\",\"baseUrl\":\"http://localhost:4141\"},\"opencodeProxy\":{\"kind\":\"proxy\",\"baseUrl\":\"http://localhost:4242\"}}" > "$HOST"
    startcheck "$a" && startcheck "$o" || exit 3
    # An explicit proxy role used to launch on the subscription and never reach the proxy.
    jq ".[].roles.builder = \"proxy\"" "$HOST" > "$HOST.new" && mv "$HOST.new" "$HOST" || exit 4
    startcheck "$a" && startcheck "$o"'
  [ "$RC" = 0 ] && diff -u - "$STUB/routes" <<'EOF' || fail "wrong login fallback (exit $RC): $(cat "$T/$CASE/run.out" "$STUB/routes")"
agy login direct
oc login direct
agy login direct
agy gem-key direct
oc login direct
oc oc-key direct
agy login direct
agy no-key http://localhost:4141
oc login direct
oc no-key http://localhost:4242
agy no-key http://localhost:4141
oc no-key http://localhost:4242
EOF
}

# Bug it catches: issue 7's builder is set to the project's OpenCode model at medium, which OpenCode refused; the
# check before the card is put back (startagain()) read the project's builder seat, with no effort, so the check passed
# and the card was put back to fail again at #medium. The check is of issue 7's own seat: its effort, medium.
t_ocstartnowissue() {
  ocsetup
  loop control card 7 builder opencode:prov/mod-1 medium > "$T/$CASE/set" 2>&1 || fail "control card 7 builder opencode:prov/mod-1 medium was refused: $(cat "$T/$CASE/set")"
  # turncards: issue 7's card, blocked an hour ago by a session that did not start (its spent's start, as nostart()
  # writes it); startcheck: records the check it is asked for and fails, as OpenCode refuses medium, so no retry runs.
  # shellcheck disable=SC2016 # expanded in the engine shell
  fx_in 'turncards() { jq -cn "{card: \"c1-7\", issue: 7, step: \"blocked\", time: (now - 3600 | todate), spent: {start: {seat: \"builder\", cli: \"opencode\", model: \"opencode:prov/mod-1\"}}}"; }
    startcheck() { printf "%s\n" "$1" >> "$T/$CASE/checks"; return 1; }
    startagain "[{\"number\": 7}]"'
  [ "$RC" = 0 ] && [ "$(jq -sc 'map([.model, .effort])' "$T/$CASE/checks" 2>/dev/null)" = '[["opencode:prov/mod-1","medium"]]' ] \
    || fail "startagain() of issue 7, whose builder is opencode:prov/mod-1 at medium, did not check that effort: $RC $(cat "$T/$CASE/checks" "$T/$CASE/run.out" 2>&1)"
}

# Bug it catches: startagain() read only the issues of the open GitHub list, so a main-red fix card (issue 0) whose
# fix the API refused at each try (its spent's start the fix seat, as apitries() writes it) stayed blocked once a check
# session on that seat started. The main-red card is put back by its id; the Tests page card of issue 0 beside it,
# which startonce() never lets through, is not.
t_ocstartnowmainred() {
  setup '[]'
  jq -cn '{start: {seat: "fix", cli: "claude", model: "m"}} as $s | (now - 3600 | todate) as $t
    | ["c20261209T010321-p-0", "x"], ["c20261209T010324-p-0", null] | . as [$c, $r]
    | {card: $c, issue: 0, step: "picked", time: $t, tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: ""} + (if $r then {mainRed: $r} else {} end),
      {card: $c, issue: 0, step: "blocked", time: $t, tokens: {claude: 0, codex: 0}, result: "failed", sha: "", reason: "api", spent: $s}' >> "$ST/cards.jsonl"
  # shellcheck disable=SC2016 # expanded in the engine shell
  fx_in 'startcheck() { printf "%s\n" "$1" >> "$T/$CASE/checks"; }; retry() { echo "retried $1"; }
    startagain "[{\"number\": 7}]"'
  [ "$(grep '^retried' "$T/$CASE/run.out")" = 'retried c20261209T010321-p-0' ] && [ "$(jq -sc 'map(.seat)' "$T/$CASE/checks" 2>/dev/null)" = '["fix"]' ] \
    || fail "startagain() with main-red fix card c20261209T010321-p-0 blocked on the fix seat did not put it back alone after one check: $(cat "$T/$CASE/checks" "$T/$CASE/run.out" 2>&1)"
}

# Self-heals entry hb259a0d3ffaf. Bug it catches: startonce() let only a main-red fix card of issue 0 through, so a
# Self-heals batch card (noIssue) the API refused at each try stayed blocked once a check session started. Each card
# below is the second of its entry: the first card of entry e1 was given back by testpick()'s own first retry
# (TCRETRY), which is no such put-back, so e1's card goes back; the first card of entry e2 was put back so already
# (a blocked line with the seat, no TCRETRY), so e2's card stays blocked.
t_ocstartnowheals() {
  setup '[]'
  local tc
  # shellcheck disable=SC2016 # expanded in the engine shell
  fx_in 'echo "$TCRETRY"'; tc=$(<"$T/$CASE/run.out") && [ -n "$tc" ] || fail "the engine's TCRETRY could not be read"
  jq -cn --arg tc "$tc" '{start: {seat: "fix", cli: "claude", model: "m"}} as $s | (now - 7200 | todate) as $t
    | ["c20261209T010000-p-0", "e1", $tc], ["c20261209T010001-p-0", "e2", null] | . as [$c, $e, $w]
    | {card: $c, issue: 0, step: "picked", time: $t, tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: "", noIssue: "Self-heals batch: area:engine", entry: $e},
      {card: $c, issue: 0, step: "blocked", time: $t, tokens: {claude: 0, codex: 0}, result: "failed", sha: "", reason: "api", spent: $s} + if $w then {retriedWhy: $w} else {} end' \
    >> "$ST/retried.jsonl" || fail "the first cards of e1 and e2 could not be written"
  jq -cn '{start: {seat: "fix", cli: "claude", model: "m"}} as $s | (now - 3600 | todate) as $t
    | ["c20261209T020000-p-0", "e1"], ["c20261209T020001-p-0", "e2"] | . as [$c, $e]
    | {card: $c, issue: 0, step: "picked", time: $t, tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: "", noIssue: "Self-heals batch: area:engine", entry: $e},
      {card: $c, issue: 0, step: "blocked", time: $t, tokens: {claude: 0, codex: 0}, result: "failed", sha: "", reason: "api", spent: $s}' >> "$ST/cards.jsonl"
  # shellcheck disable=SC2016 # expanded in the engine shell
  fx_in 'startcheck() { printf "%s\n" "$1" >> "$T/$CASE/checks"; }; retry() { echo "retried $1"; }
    startagain "[{\"number\": 7}]"'
  [ "$(grep '^retried' "$T/$CASE/run.out")" = 'retried c20261209T020000-p-0' ] \
    || fail "startagain() did not put back e1's Self-heals batch card alone (e2's was put back once already): $(cat "$T/$CASE/run.out")"
}

# Bug (#3782): routes() had no antigravity branch, so antigravity builder/reviewer seats fell into Codex and ran
# `codex exec -m <gemini-model>` whenever codexProxy was set, or printed (codex) direct and ignored antigravityProxy.
t_agyroutes() {
  local d=$T/$CASE/ar
  setup '[]'
  agystub
  mkdir -p "$d/bin" "$XDG_CONFIG_HOME/conveyor/keys"
  seatset model gem-1 antigravity && seatset reviewer gem-1 antigravity
  # stub: fail and record if routes() ever falls through to Codex for an antigravity seat
  printf '#!/usr/bin/env bash\necho "$*" >> "%s/codex-called"\nexit 99\n' "$d" > "$d/bin/codex" && chmod +x "$d/bin/codex"
  # shellcheck disable=SC2016 # expanded inside fx_in
  PATH=$d/bin:$PATH fx_in '
    unset GOOGLE_GEMINI_BASE_URL
    # 1. codexProxy set, no antigravityProxy or key: direct, never invokes codex.
    echo "{\"codexProxy\":{\"kind\":\"subscription\"}}" > "$HOST"
    routes > "'"$d"'/direct.out" 2>&1 || exit 11
    [ ! -e "'"$d"'/codex-called" ] || exit 12
    # 2. GOOGLE_GEMINI_BASE_URL in env.
    GOOGLE_GEMINI_BASE_URL=http://localhost:5151 routes > "'"$d"'/env.out" 2>&1 || exit 13
    # 3. antigravityProxy subscription overrides keys/antigravity.key.
    (umask 077; echo gem-key > "${HOST%/*}/keys/antigravity.key")
    echo "{\"antigravityProxy\":{\"kind\":\"subscription\"},\"codexProxy\":{\"kind\":\"subscription\"}}" > "$HOST"
    routes > "'"$d"'/sub.out" 2>&1 || exit 14
    # 4. Keyless antigravityProxy: fallback (default) for builder, proxy for reviewer.
    echo "{\"antigravityProxy\":{\"kind\":\"proxy\",\"baseUrl\":\"http://localhost:4141\",\"roles\":{\"reviewer\":\"proxy\"}}}" > "$HOST"
    routes > "'"$d"'/px.out" 2>&1 || exit 15
    # 5. Direct keys/antigravity.key mode 600 passes; mode 644 fails.
    echo "{}" > "$HOST"
    routes > "'"$d"'/key600.out" 2>&1 || exit 16
    chmod 644 "${HOST%/*}/keys/antigravity.key"
    ! routes > "'"$d"'/key644.out" 2>&1 || exit 17
    chmod 600 "${HOST%/*}/keys/antigravity.key"
    # 6. Explicit keyFile missing fails.
    echo "{\"antigravityProxy\":{\"kind\":\"proxy\",\"baseUrl\":\"http://localhost:4141\",\"keyFile\":\"/nonexistent/agy.key\"}}" > "$HOST"
    ! routes > "'"$d"'/nokey.out" 2>&1 || exit 18
    # 7. Invalid kind/baseUrl shape fails.
    echo "{\"antigravityProxy\":{\"kind\":\"api\",\"baseUrl\":\"http://localhost:4141\"}}" > "$HOST"
    ! routes > "'"$d"'/badurl.out" 2>&1 || exit 19
    # 8. Non-object antigravityProxy fails.
    echo "{\"antigravityProxy\":\"bad\"}" > "$HOST"
    ! routes > "'"$d"'/badobj.out" 2>&1 || exit 20
    # 9. Invalid JSON host file fails.
    echo "[" > "$HOST"
    ! routes > "'"$d"'/badjson.out" 2>&1 || exit 21
  '
  [ "$RC" = 0 ] || fail "t_agyroutes failed (exit $RC): $(cat "$T/$CASE/run.out" "$d"/*.out 2>/dev/null)"
  [ ! -e "$d/codex-called" ] || fail "routes() invoked codex for antigravity: $(cat "$d/codex-called")"
  grep -qxF 'builder: gem-1 (antigravity) direct' "$d/direct.out" \
    && grep -qxF 'reviewer: gem-1 (antigravity) direct' "$d/direct.out" \
    && grep -qxF 'builder: gem-1 (antigravity) through http://localhost:5151, from the environment Conveyor runs in' "$d/env.out" \
    && grep -qxF 'builder: gem-1 (antigravity) on its own login' "$d/sub.out" \
    && grep -qxF 'reviewer: gem-1 (antigravity) on its own login' "$d/sub.out" \
    && grep -qxF 'builder: gem-1 (antigravity) on its own login, then when its login fails through http://localhost:4141 (no key)' "$d/px.out" \
    && grep -qxF 'reviewer: gem-1 (antigravity) through http://localhost:4141 (no key)' "$d/px.out" \
    && grep -qF 'builder: gem-1 (antigravity) on its own login, then when its login fails through the Gemini API, key in the key file ' "$d/key600.out" \
    && grep -qF 'mode 644' "$d/key644.out" \
    && grep -qF 'the service finds no key: the key file /nonexistent/agy.key is not there' "$d/nokey.out" \
    && grep -qF 'check antigravityProxy kind and baseUrl' "$d/badurl.out" \
    && grep -qF 'could not read antigravityProxy in ' "$d/badobj.out" \
    && grep -qF 'could not read antigravityProxy in ' "$d/badjson.out" \
    || fail "unexpected antigravity route output: $(head -n 20 "$d"/*.out)"
}

# Bug it catches (#3912): in bash 5.3, a caught signal (the loop's URG trap) arriving during setup of the bare pipeline
# in startonce() (lib/session.sh) leaves the loop waiting on stdb ask issue retried 0 while holding the read end, so
# stdb blocks on a full 64 KiB pipe and jq never starts. Wrapping the pipeline in a subshell resets caught traps
# before bash sets up the pipe, so startagain() finishes with > 64 KiB of issue-0 retried records and still counts wakes.
t_startoncesigurg() {
  local pad i n
  setup '[]'
  printf -v pad '%0300d' 0
  # Add valid issue-0 picked lines so stdb ask issue retried 0 exceeds the 64 KiB Linux pipe buffer.
  for i in $(seq 1 300); do
    printf '{"card":"pad-%d","issue":0,"step":"picked","time":"2026-11-18T09:00:00Z","tokens":{"claude":0,"codex":0},"result":"ok","sha":"","reason":"","repo":"r","title":"%s"}\n' "$i" "$pad"
  done >> "$ST/retried.jsonl"
  jq -cn '{start: {seat: "fix", cli: "claude", model: "m"}} as $s | (now - 3600 | todate) as $t
    | {card: "c20261209T010321-p-0", issue: 0, step: "picked", time: $t, tokens: {claude: 0, codex: 0}, result: "ok", sha: "", reason: "", mainRed: "x"},
      {card: "c20261209T010321-p-0", issue: 0, step: "blocked", time: $t, tokens: {claude: 0, codex: 0}, result: "failed", sha: "", reason: "api", spent: $s}' >> "$ST/cards.jsonl"
  # shellcheck disable=SC2016 # expanded inside fx_in's shell
  fx_in "$(sigurg_wrap 'startcheck() { :; }
retry() { echo "retried $1"; }
for _ in $(seq 1 40); do
  rm -f "$ST/startcheck"
  startagain "[{\"number\": 7}]"
done')"
  [ "$RC" = 0 ] || fail "startagain deadlocked or failed under SIGURG with > 64 KiB issue-0 retried records (exit $RC): $(tail -n 20 "$T/$CASE/run.out")"
  n=$(sed -n 's/^nudged=//p' "$T/$CASE/run.out")
  [[ $n =~ ^[1-9][0-9]*$ ]] || fail "the loop's URG trap did not record any wakes during startagain: $(cat "$T/$CASE/run.out")"
  [ "$(grep -c '^retried c20261209T010321-p-0$' "$T/$CASE/run.out")" = 40 ] \
    || fail "startagain did not put back main-red fix card c20261209T010321-p-0 on every iteration: $(tail -n 20 "$T/$CASE/run.out")"
}
