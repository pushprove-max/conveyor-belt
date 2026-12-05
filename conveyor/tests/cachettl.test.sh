#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 300
# The limit is the whole file's in a card's test step (lib/fileeach.sh), and each of its 16 cases waits there for a test
# slot of its own. They run in some 16 s one after another, but on a busy step the waits for slots took the file past
# 120 s (times the load factor) with no case failed: all 3 flaky sightings were that time-out (#1772).
# Engine cases: a Claude call that runs without the card settings (--setting-sources "" and no --settings) gets the
# card settings' prompt cache lifetime, so it does not write its cache at the 1-hour price; a build session keeps the
# value of its own settings file. Both get the Bash tool's wait cap for that lifetime (BASH_MAX_TIMEOUT_MS) and the
# auto-compact window (CLAUDE_CODE_AUTO_COMPACT_WINDOW). The step line's cacheFirst (the cache read and write of a session's first answer) is
# read, kept over the tries of a step, and passed by the record check; a Codex review line's (its first turn's input and
# cached input) too.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
# The engine folder, as lib.sh sets it: named here too, so the release closure (tools/closure.sh) follows this file's paths.
SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)

# One issue, 7, with a stub claude that logs the prompt cache lifetime of each call (the one in its environment, and
# the one in the settings file it was given with --settings, if any) in $STUB/ttl, and answers with a result.
# The environment of the run names the 1-hour lifetime, as a Foreman session's does: a call that got none from the
# engine would write at that price.
ttlsetup() {
  setup "[$(issue 7 2026-01-01)]"; printf '%s\n' "$GO" > "$STUB/review.1"
  unset ANTHROPIC_BASE_URL ANTHROPIC_AUTH_TOKEN ANTHROPIC_API_KEY ENABLE_TOOL_SEARCH
  export CLAUDE_CODE_PROMPT_CACHE_TTL=1h; unset BASH_MAX_TIMEOUT_MS CLAUDE_CODE_AUTO_COMPACT_WINDOW
  # stub: the shared claude stub does not log its environment or the settings file it was given
  cat > "$STUB/claude" <<'EOF'
#!/usr/bin/env bash
cat > /dev/null; f=''
while [ $# -gt 0 ]; do [ "$1" != --settings ] || f=$2; shift; done
echo "env=${CLAUDE_CODE_PROMPT_CACHE_TTL:-unset} settings=$([ -z "$f" ] && echo none || jq -r '.env.CLAUDE_CODE_PROMPT_CACHE_TTL // "unset"' "$f")" >> "$STUB/ttl"
echo "env=${BASH_MAX_TIMEOUT_MS:-unset} settings=$([ -z "$f" ] && echo none || jq -r '.env.BASH_MAX_TIMEOUT_MS // "unset"' "$f")" >> "$STUB/cap"
echo "env=${CLAUDE_CODE_AUTO_COMPACT_WINDOW:-unset} settings=$([ -z "$f" ] && echo none || jq -r '.env.CLAUDE_CODE_AUTO_COMPACT_WINDOW // "unset"' "$f")" >> "$STUB/win"
[ -z "$f" ] || jq -c '[.env.BASH_MAX_OUTPUT_LENGTH, .permissions.deny]' "$f" >> "$STUB/outcut"
echo '{"type":"result","is_error":false,"result":"F1 DECLINE: wrong","num_turns":1,"usage":{"input_tokens":3,"cache_creation_input_tokens":0,"cache_read_input_tokens":0,"output_tokens":2}}'
EOF
  chmod +x "$STUB/claude"
}
# <commands>, run in the engine shell as `conveyor.sh run` makes it, with no loop run; their output is in $T/$CASE/out.
ttleng() {
  mkdir -p "$T/$CASE/cards"
  ( export CONVEYOR_MAIN=$R CONVEYOR_CARDS=$T/$CASE/cards; . "$SRC/conveyor.sh" state-dir > /dev/null \
    && eval "$(grep '^\. "\$HERE/lib/' "$SRC/commands/run.sh")" && names && eval "$1" ) > "$T/$CASE/out" 2>&1
}
# <commands>: the one call they make logged env=5m, from the card settings, and no settings file of its own.
ttlone() {
  ttlsetup; ttleng "$1" || fail "the call failed: $(cat "$T/$CASE/out")"
  [ "$(cat "$STUB/ttl" 2>/dev/null)" = "env=5m settings=none" ] || fail "the call did not get the card settings' 5-minute cache lifetime: $(cat "$STUB/ttl" 2>&1) $(cat "$T/$CASE/out")"
}

# Bug: the findings judge ran with no cache lifetime and wrote 48M cache tokens at the 1-hour price.
t_ttljudge() { ttlone 'w=$CARDS/c7 && git -C "$MAIN" worktree add -q --detach "$w" && judgecall "$w" judge "F1 a finding"'; }
# Bug: the pick judge (askmodel()) wrote its cache at the 1-hour price.
t_ttlpick() { ttlone 'd=$T/$CASE/ask && mkdir -p "$d" && askmodel "$d" 60 low "" question'; }
# Bug: the Test page judge (a test action) wrote its cache at the 1-hour price.
t_ttltarun() {
  ttlone 'w=$CARDS/ta && mkdir -p "$w" "$TESTACTS" && tarun "{\"id\": \"tt1\", \"cli\": \"claude\", \"model\": \"m\", \"effort\": \"low\", \"action\": \"explain\"}" "$w" question'
}
# Bug: a Claude review wrote its cache at the 1-hour price.
t_ttlreview() {
  ttlone 'w=$CARDS/c7 && git -C "$MAIN" worktree add -q --detach "$w" && claudereview "$w" brief instructions m low'
}
# Bug: the start check of a seat wrote its cache at the 1-hour price.
t_ttlcheck() { ttlone 'startcheck "{\"seat\": \"reviewer\", \"cli\": \"claude\", \"model\": \"m\", \"account\": \"\"}"'; }
# Bug: the route check of a Claude seat (doctor, setup) wrote its cache at the 1-hour price.
t_ttlroute() { ttlone 'routecall claude m'; }
# <cache lifetime or ''> <the build's settings cap> <the review's env cap>: with card settings of that cache lifetime
# (the repository's card-settings.json for 5m, a copy that keeps its 240000 cap otherwise), a build session's
# settings file and then a Claude review's environment, in the same worktree, hold those Bash wait caps
# (BASH_MAX_TIMEOUT_MS), in $STUB/cap.
capboth() {
  ttlsetup
  if [ "$1" != 5m ]; then
    jq --arg t "$1" 'if $t == "" then del(.env.CLAUDE_CODE_PROMPT_CACHE_TTL) else .env.CLAUDE_CODE_PROMPT_CACHE_TTL = $t end' \
      "$SRC/card-settings.json" > "$T/$CASE/cs.json" && export CONVEYOR_CARD_SETTINGS=$T/$CASE/cs.json
  fi
  ttleng 'w=$CARDS/c20260101T000000-r-7 && git -C "$MAIN" worktree add -q --detach "$w" && cardsettings "$w.settings" && session "$w" go \
    && claudereview "$w" brief instructions m low' \
    || fail "the build or the review failed with cache lifetime '$1': $(cat "$T/$CASE/out")"
  [ "$(cat "$STUB/cap" 2>/dev/null)" = "env=unset settings=$2"$'\n'"env=$3 settings=none" ] \
    || fail "with cache lifetime '$1', the build's settings cap is not $2 or the review's env cap is not $3: $(cat "$STUB/cap" 2>&1) $(cat "$T/$CASE/out")"
}
# Bug: a card session's Bash tool could wait 10 minutes in the foreground, past its 5-minute prompt cache: the build
# and the review are both capped at the brief's 4 minutes.
t_cap5m() {
  capboth 5m 240000 240000
  # Bug: a card session on a 1M-context model compacted only near the end of that window. The build gets the
  # 400000-token auto-compact window from its settings file, the review (no settings file) from its environment.
  [ "$(cat "$STUB/win" 2>/dev/null)" = "env=unset settings=400000"$'\n'"env=400000 settings=none" ] \
    || fail "the build's settings or the review's environment has no CLAUDE_CODE_AUTO_COMPACT_WINDOW=400000: $(cat "$STUB/win" 2>&1) $(cat "$T/$CASE/out")"
  # Bug (#2883): a build session held each long Bash output, and each whole lockfile, minified or map file it read, and
  # read it again on every later request. The build starts with a settings file that cuts a Bash output at 12000
  # characters and denies those eight reads.
  [ "$(cat "$STUB/outcut" 2>/dev/null)" = '["12000",["Read(**/package-lock.json)","Read(**/yarn.lock)","Read(**/pnpm-lock.yaml)","Read(**/Cargo.lock)","Read(**/poetry.lock)","Read(**/*.min.js)","Read(**/*.min.css)","Read(**/*.map)"]]' ] \
    || fail "the build session did not start with BASH_MAX_OUTPUT_LENGTH 12000 and the eight read deny rules: $(cat "$STUB/outcut" 2>&1) $(cat "$T/$CASE/out")"
}
# Bug: with the 1-hour cache, a cap fixed at 4 minutes (the file's own 240000) would stay: both get 55 minutes, from
# the cache lifetime, the same in the build's settings and the review's environment.
t_cap1h() { capboth 1h 3300000 3300000; }
# Card settings with no cache lifetime (bashcap() gives another one, such as 30m, the same nothing) add no cap: the
# review keeps the environment it has, and the build keeps the cap its settings file has.
t_capnone() { capboth '' 240000 unset; }
# The build session is given the 5-minute value by its settings file, not by the environment: the engine adds nothing
# to its environment, so the file's value is what it runs with.
t_ttlbuild() {
  ttlsetup; unset CLAUDE_CODE_PROMPT_CACHE_TTL
  ttleng 'w=$CARDS/c20260101T000000-r-7 && git -C "$MAIN" worktree add -q --detach "$w" && cardsettings "$w.settings" && session "$w" go' || fail "the build session failed: $(cat "$T/$CASE/out")"
  [ "$(cat "$STUB/ttl" 2>/dev/null)" = "env=unset settings=5m" ] || fail "the build session's cache lifetime is not the one of its settings file alone: $(cat "$STUB/ttl" 2>&1) $(cat "$T/$CASE/out")"
}
# What the step line's cacheFirst is: SESSIONREAD (jq/sessionread.jq) run on a session output, as session1() does.
cfread() { printf '%s\n' "$1" | jq -cRn --arg m m --arg e low --argjson s 1 "$(<"$SRC/jq/sessionread.jq")" | tail -n 1; }
cfans() { echo "{\"type\":\"assistant\",\"message\":{\"id\":\"$1\",\"model\":\"m\",\"usage\":{\"input_tokens\":1,\"output_tokens\":2,\"cache_read_input_tokens\":$2,\"cache_creation_input_tokens\":$3}}}"; }
CFRES='{"type":"result","is_error":false,"num_turns":2,"usage":{"input_tokens":2,"cache_creation_input_tokens":9,"cache_read_input_tokens":9,"output_tokens":4}}'
# Bug: the step line did not say how much cache the first answer read and wrote, so the share of a late Fix's write that
# the Build session had already written could not be measured. The second answer must not replace the first.
t_cachefirst() {
  local f; f=$(cfread "$(cfans a 20000 5000; cfans b 25000 700; echo "$CFRES")")
  [ "$(jq -c .cacheFirst <<<"$f")" = '{"read":20000,"write":5000}' ] || fail "cacheFirst is not the first answer's cache read and write: $f"
}
# Bug: the step line kept a session's totals only, not how many requests it made or how large its context was at each,
# so no one could tell where its cache reads came from. Each request counts once (an answer's events repeat its id; a
# message no model answered is none), its band is input + cache write + cache read, and 50K and 150K fall in the middle band.
t_readbands() {
  local f syn='{"type":"assistant","message":{"id":"s","model":"<synthetic>","usage":{"input_tokens":0,"output_tokens":0,"cache_read_input_tokens":0,"cache_creation_input_tokens":0}}}'
  f=$(cfread "$(cfans a 20000 9999; cfans a 20000 9999; cfans b 70000 9999; cfans c 190000 9999; echo "$syn"; echo "$CFRES")")
  [ "$(jq -c '.stats | [.requests, .readBands]' <<<"$f")" = '[3,{"lt50k":{"n":1,"read":20000},"k50to150k":{"n":1,"read":70000},"gt150k":{"n":1,"read":190000}}]' ] \
    || fail "requests and readBands of three requests at 30K, 80K and 200K are wrong: $f"
  f=$(cfread "$(cfans d 40000 9999; cfans e 140000 9999)")
  # Also catches a band that keeps its last request's read in place of the sum (40000 + 140000).
  [ "$(jq -c '.stats.readBands' <<<"$f")" = '{"lt50k":{"n":0,"read":0},"k50to150k":{"n":2,"read":180000},"gt150k":{"n":0,"read":0}}' ] \
    || fail "a 50K or a 150K context is not in the middle band, or its reads are not added: $f"
  f=$(cfread "$CFRES")
  jq -e '.stats | has("requests") or has("readBands") | not' <<<"$f" > /dev/null || fail "a session with no answer that has usage has requests or readBands: $f"
}
# Bug: a session with no answer that has usage got a cacheFirst of zeros, which reads as a first answer that used no cache.
t_cachefirstnone() {
  local f; f=$(cfread "$CFRES")
  jq -e 'has("cacheFirst") | not' <<<"$f" > /dev/null || fail "a session with no answer that has usage has a cacheFirst: $f"
  [ "$(jq -c .usage.read <<<"$f")" = 9 ] || fail "the line is not written as before: $f"
}
# Bug: a resumed or retried try wrote its own first answer over the first try's cacheFirst: the resumed one reads the
# whole earlier context, so it says nothing of what the session started from. Both folds of a step's tries (apitries()'s
# APIFOLD, a stall's BOTHTRIES) keep the first try's value.
t_cachefirstfold() {
  ttlsetup; local first later
  first=$(cfread "$(cfans a 20000 5000; echo "$CFRES")"); later=$(cfread "$(cfans b 90000 100; echo "$CFRES")")
  FIRST=$first LATER=$later ttleng 'jq -c --argjson p "$FIRST" "$APIFOLD" <<<"$LATER"; jq -c --argjson f "{\"reason\": \"stalled\", \"spent\": $FIRST}" "$BOTHTRIES" <<<"$LATER"' \
    || fail "the fold failed: $(cat "$T/$CASE/out")"
  [ "$(jq -c .cacheFirst "$T/$CASE/out" | sort -u)" = '{"read":20000,"write":5000}' ] || fail "a folded step line lost the first try's cacheFirst: $(cat "$T/$CASE/out")"
  [ "$(wc -l < "$T/$CASE/out")" = 2 ] || fail "a fold printed no line: $(cat "$T/$CASE/out")"
  # Bug: both folds kept the last try's requests and readBands alone, so a stalled 25K request and a resumed 90K one
  # read as one request in the middle band.
  [ "$(jq -c '.stats | [.requests, .readBands]' "$T/$CASE/out" | sort -u)" = '[2,{"lt50k":{"n":1,"read":20000},"k50to150k":{"n":1,"read":90000},"gt150k":{"n":0,"read":0}}]' ] \
    || fail "a folded step line did not add both tries' requests and readBands: $(cat "$T/$CASE/out")"
}
# Bug: the record check (pylib/schema.py) did not know cacheFirst, so every step line that held it was refused and set aside:
# the build line was gone from the card's records. A whole cacheFirst passes; one that is not {read, write} numbers is refused.
t_cachefirstcheck() {
  local b='{"card":"c1","issue":1,"reason":"","result":"ok","sha":"","step":"build","time":"2026-11-01T00:00:00Z","tokens":{"claude":1,"codex":0}' bad
  bad=$(printf '%s\n' "$b,\"cacheFirst\":{\"read\":20000,\"write\":5000}}" "$b,\"cacheFirst\":{\"read\":\"x\",\"write\":5}}" "$b,\"cacheFirst\":{\"read\":1}}" "$b,\"cacheFirst\":[]}" \
    | checkrecs) || fail "the record check did not run"
  [ "$(cut -f1 <<<"$bad" | tr '\n' ' ')" = '2 3 4 ' ] || fail "the check does not pass a whole cacheFirst (line 1) and refuse a text, a missing or a non-object one (lines 2 to 4); it refused: $bad"
}
# Bug (#2882): a Codex review line kept its turn totals only, so no one could tell whether its uncached input was new
# content or a missed prefix. REVIEWREAD (lib/session.sh) keeps its first turn's {input, cached}: the first turn's, not
# the sum or the last of two turns; none when no turn completed and the running total ($run) is read instead.
t_cachefirstcodexreview() {
  setup '[]'; local u='{"type":"turn.completed","usage":{"input_tokens":%s,"cached_input_tokens":%s,"output_tokens":5}}\n'
  # shellcheck disable=SC2059 # $u is the format, one usage line
  printf "$u$u" 1000 600 2000 1400 > "$T/$CASE/two" && : > "$T/$CASE/none" || fail "the Codex events could not be written"
  fx_in 'rr() { jq -cRn --arg m cx-1 --arg e low --argjson s 1 --argjson run "$1" "$REVIEWREAD" "$2" | jq -c "if has(\"cacheFirst\") then .cacheFirst else \"none\" end"; }
    for x in "$(rr null "$T/$CASE/two")" "$(rr "{\"input_tokens\":400,\"cached_input_tokens\":100,\"output_tokens\":3}" "$T/$CASE/none")" "$(rr null "$T/$CASE/none")"; do
      printf "%s " "${x:-empty}"; done'
  [ "$(cat "$T/$CASE/run.out")" = '{"input":1000,"cached":600} "none" empty ' ] \
    || fail "REVIEWREAD on two turns, on none with a running total, on none with no total: cacheFirst $(cat "$T/$CASE/run.out"), not the first turn's {input 1000, cached 600}, then none, then no line"
}
# Bug (#2882): the record check knew only a Claude line's cacheFirst {read, write}, so a Codex review line with its first
# turn's {input, cached} was refused and set aside. A whole one passes; a text, a half or a mix of the two shapes is refused.
t_cachefirstcodexcheck() {
  local b='{"card":"c1","issue":1,"reason":"","result":"ok","sha":"","step":"review","time":"2026-11-01T00:00:00Z","tokens":{"claude":0,"codex":1}' bad
  bad=$(printf '%s\n' "$b,\"cacheFirst\":{\"input\":1000,\"cached\":600}}" "$b,\"cacheFirst\":{\"input\":\"x\",\"cached\":6}}" "$b,\"cacheFirst\":{\"input\":1}}" \
    "$b,\"cacheFirst\":{\"input\":1,\"cached\":1,\"read\":1}}" | checkrecs) || fail "the record check did not run"
  [ "$(cut -f1 <<<"$bad" | tr '\n' ' ')" = '2 3 4 ' ] || fail "the check does not pass a whole Codex cacheFirst (line 1) and refuse a text, a half or a mixed one (lines 2 to 4); it refused: $bad"
}
