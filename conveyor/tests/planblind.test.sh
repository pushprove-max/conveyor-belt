#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# Engine cases: the blind reviewer seats of a plan review (prvblind() of lib/planreview.sh): no seat reads another's
# output while they run, and each seat's output and exit is read however early it ends.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# Follow-up of 3237 (F1). Bug it catches: prvblind() held each seat's output file open in the review's shell while the
# seats ran, so a seat read another's output through /proc/<review>/fd/<n> (Linux). Seat 1 writes its output, then
# runs on until seat 2 has read each file the review's shell holds open (FIFO barriers a and b). With no /proc (macOS)
# there is no such read to make.
t_planblindrunning() {
  local d lim
  [ -d /proc/self/fd ] || return 0
  setup '[]'
  d=$T/$CASE lim=$(loadlimit 30); mkfifo "$d/a" "$d/b"
  # shellcheck disable=SC2016 # expanded where fx_in runs it
  fx_in '. "$HERE/lib/planrun.sh" && . "$HERE/lib/planreview.sh" || exit 9
    me=$BASHPID prvstopped="" prvlive=()
    peek() { local f v; v=$(for f in /proc/"$me"/fd/*; do [ ! -f "$f" ] || cat "$f"; done 2> /dev/null); [[ $v == *out-of-seat-1* ]]; }
    prvseat() { if [ "$2" = 1 ]; then echo out-of-seat-1; echo > "'"$d"'/a"; timeout '"$lim"' head -n 1 "'"$d"'/b" > /dev/null; return 0; fi
      timeout '"$lim"' head -n 1 "'"$d"'/a" > /dev/null; if peek; then echo seen; else echo blind; fi; echo > "'"$d"'/b"; }
    prvblind s wt "{\"seat\":1,\"cli\":\"c\",\"model\":\"m\",\"effort\":\"e\"}" "{\"seat\":2,\"cli\":\"c\",\"model\":\"m\",\"effort\":\"e\"}"
    echo "rc=$? one=${prvo[1]} two=${prvo[2]}"'
  [ "$(tail -n 1 "$d/run.out")" = "rc=0 one=out-of-seat-1 two=blind" ] \
    || fail "seat 2 read seat 1's output through the review's descriptors while both ran: $(cat "$d/run.out")"
}
# Follow-up of 3237 (E2). Bug it catches: prvblind() waited for its seats with `wait -n`, which before bash 5.3 can miss
# a seat that ended before the wait began; the next wait gave 127 and the review failed before it priced its seats.
# Seat 1 ends and is reaped before seat 2 starts: the review's read of seat 2's settings (jqget()) is held until then.
# wait_until: the reap of seat 1 has no event to wait on.
t_planblindearly() {
  local d lim
  setup '[]'
  d=$T/$CASE lim=$(loadlimit 30)
  # shellcheck disable=SC2016 # expanded where fx_in runs it
  fx_in '. "$HERE/lib/planrun.sh" && . "$HERE/lib/planreview.sh" || exit 9
    prvstopped="" prvlive=(); eval "first_$(declare -f jqget)"
    jqget() { [ "$1" = "${1/\"seat\":2/}" ] || WAIT_CEILING='"$lim"' wait_until "[ -s '"$d"'/p ] && ! kill -0 \$(cat '"$d"'/p)" > /dev/null 2>&1; first_jqget "$@"; }
    prvseat() { [ "$2" != 1 ] || echo "$BASHPID" > "'"$d"'/p"; echo "out-$2"; return "$2"; }
    prvblind s wt "{\"seat\":1,\"cli\":\"c\",\"model\":\"m\",\"effort\":\"e\"}" "{\"seat\":2,\"cli\":\"c\",\"model\":\"m\",\"effort\":\"e\"}"
    echo "rc=$? one=${prvo[1]}/${prvrc[1]} two=${prvo[2]}/${prvrc[2]}"'
  [ "$(tail -n 1 "$d/run.out")" = "rc=0 one=out-1/1 two=out-2/2" ] \
    || fail "a seat that ended before the review's wait began was lost: $(cat "$d/run.out")"
}
# Follow-up of 3237 (F1). Bug it catches: prvblind() kept each seat's output open in the review's shell until every
# seat had ended, so a seat that still ran read an ended seat's output through /proc/<review>/fd/<n> (Linux). Seat 1
# ends at once; seat 2 runs until the review's shell holds no descriptor that gives seat 1's output (blind), or for
# the bound (seen). wait_until: the review's close of seat 1's descriptors has no event to wait on. With no /proc
# (macOS) there is no such read to make.
t_planreviewblindfds() {
  local lim
  [ -d /proc/self/fd ] || return 0
  setup '[]'
  lim=$(loadlimit 30)
  # shellcheck disable=SC2016 # expanded where fx_in runs it
  fx_in '. "$HERE/lib/planrun.sh" && . "$HERE/lib/planreview.sh" || exit 9
    me=$BASHPID prvstopped="" prvlive=()
    peek() { local f v; v=$(for f in /proc/"$me"/fd/*; do [[ $(readlink "$f") != *conveyor-seat.* ]] || cat "$f"; done 2> /dev/null); [[ $v == *out-of-seat-1* ]]; }
    prvseat() { [ "$2" = 2 ] || { echo out-of-seat-1; return 0; }; if WAIT_CEILING='"$lim"' wait_until "! peek" > /dev/null 2>&1; then echo blind; else echo seen; fi; }
    prvblind s wt "{\"seat\":1,\"cli\":\"c\",\"model\":\"m\",\"effort\":\"e\"}" "{\"seat\":2,\"cli\":\"c\",\"model\":\"m\",\"effort\":\"e\"}"
    echo "rc=$? one=${prvo[1]} two=${prvo[2]}"'
  [ "$(tail -n 1 "$T/$CASE/run.out")" = "rc=0 one=out-of-seat-1 two=blind" ] \
    || fail "seat 2 could read seat 1's output through the review's descriptors after seat 1 ended: $(cat "$T/$CASE/run.out")"
}
# Local fixture for live blind review tests (kept here so this file imports no helper from another test file).
pb_setup() {
  mkdir -p "$XDG_CONFIG_HOME/conveyor" && jq -cn --arg a "$T/$CASE/plan-acct" '{accounts: [{name: "plan-acct", configDir: $a}]}' \
    > "$XDG_CONFIG_HOME/conveyor/host.json" || fail "the host file could not be written"
  setup '[]'
  mkdir -p "$R/docs" && printf 'alpha\n  the gate reads the key  \n' > "$R/docs/notes.txt" \
    && git -C "$R" add docs && git -C "$R" commit -qm notes || fail "main's notes.txt"
  PBID=0123456789ab
  mkdir -p "$ST/plans/$PBID/artifacts/decision" \
    && jq -cn --arg id "$PBID" '{id: $id, planRev: 2, cli: "claude", model: "claude-sonnet-5-5", effort: "high", planusd: 5,
      state: "done", run: 1, pid: null, pstart: null, created: "2026-12-01T00:00:00Z", updated: "2026-12-01T00:00:00Z", reason: null}' > "$ST/plans/$PBID/plan.json" \
    && printf '%s\n' '{"plan": "plan", "mockup": "stage1", "issues": [{"title": "a", "body": "b"}]}' > "$ST/plans/$PBID/artifacts/decision/batch" \
    || fail "the plan fixture could not be written"
}
# Issue 3910. Bug it catches: single-seat blind review published no live.json (or wrote seats/*.out early, leaked
# finding prose, or left .live.json behind on completion or failure), and planlive() dropped direct activity or
# live spend when no judge seat existed.
t_planreviewlivesingle() {
  local rp live mode listed
  pb_setup
  # stub: emits Claude tool read, prose finding, and usage then holds on a FIFO so plan list inspects mid-run state
  cat > "$STUB/claude" <<'EOF'
#!/usr/bin/env bash
case "$*" in --help) echo 'Usage: claude [options] [command] [prompt]'; exit 0 ;; esac
cat > /dev/null
jq -cn '{type: "assistant", message: {id: "m1", content: [{type: "tool_use", id: "t1", name: "Read", input: {file_path: "docs/notes.txt"}}], usage: {input_tokens: 1000, cache_creation_input_tokens: 0, cache_read_input_tokens: 0, output_tokens: 100}}}'
jq -cn '{type: "user", message: {content: [{type: "tool_result", tool_use_id: "t1", content: "ok"}]}}'
jq -cn '{type: "assistant", message: {id: "m2", content: [{type: "text", text: "SECRET_PROSE_FINDING {\"findings\": []}"}]}}'
[ ! -p "$STUB/pb-go" ] || { echo ready > "$STUB/pb-ready"; read -r _ < "$STUB/pb-go"; }
jq -cn '{type: "result", is_error: false, result: "ok", num_turns: 1, usage: {input_tokens: 1000, cache_creation_input_tokens: 0, cache_read_input_tokens: 0, output_tokens: 100}}'
EOF
  chmod +x "$STUB/claude"
  mkfifo "$STUB/pb-ready" "$STUB/pb-go" || fail "mkfifo"
  loop plan review "$PBID" --seat claude,claude-sonnet-5-5,high,arch > "$T/$CASE/out" 2>&1 & rp=$!
  pb_release() { local fd; exec {fd}<> "$STUB/pb-go" && echo go >&"$fd" && exec {fd}>&-; }
  timeout "$(loadlimit 30)" head -n 1 "$STUB/pb-ready" > /dev/null || { pb_release; wait "$rp"; fail "seat did not reach barrier: $(cat "$T/$CASE/out")"; }
  live=$ST/plans/$PBID/reviews/1/seats/1.live.json
  # Wait for watcher flush of the emitted lines before checking sidecar contents.
  WAIT_CEILING=$(loadlimit 15) wait_until "jq -e '.reads == 1 and .phase == \"writing\" and (.usage | type == \"object\")' '$live' >/dev/null 2>&1" "cat '$live' 2>&1" \
    || { pb_release; wait "$rp"; fail "live.json did not record read, writing phase and usage: $(cat "$live" 2>&1)"; }
  mode=$(stat -c '%a' "$live" 2>/dev/null || stat -f '%Lp' "$live")
  [ "$mode" = 600 ] || { pb_release; wait "$rp"; fail "live.json mode was $mode, expected 600"; }
  [ -z "$(ls "$ST/plans/$PBID/reviews/1/seats"/*.out 2>/dev/null)" ] \
    || { pb_release; wait "$rp"; fail "reviewer wrote seats/*.out while still running"; }
  ! grep -q 'SECRET_PROSE_FINDING' "$live" || { pb_release; wait "$rp"; fail "blind live.json leaked prose: $(cat "$live")"; }
  listed=$(loop plan list)
  pb_release
  wait "$rp" || fail "single-seat review failed: $(cat "$T/$CASE/out")"
  jq -e '.[0].live | .kind == "review" and .run == 1 and .alive == true
    and .activity == {phase: "writing", reads: 1, recent: ["Reading docs/notes.txt", "Writing answer"]}
    and (.lastOutputAt | type == "string") and (.usd > 0)' <<<"$listed" >/dev/null \
    || fail "single-seat live review payload wrong: $listed"
  [ -z "$(ls "$ST/plans/$PBID/reviews/1/seats"/*.live.json* 2>/dev/null)" ] \
    || fail "completed round left .live.json files: $(ls "$ST/plans/$PBID/reviews/1/seats")"
  rm -f "$STUB/pb-ready" "$STUB/pb-go"
  # Failure cleanup: a failing prvseated() must also remove .live.json.
  mkdir -p "$ST/plans/$PBID/reviews/2/seats" && printf '{}' > "$ST/plans/$PBID/reviews/2/seats/1.live.json"
  # shellcheck disable=SC2016 # expanded where fx_in runs it
  fx_in '. "$HERE/lib/planrun.sh" && . "$HERE/lib/planreview.sh" || exit 9
    prvquotes() { return 1; }
    prvreview '"$PBID"' --seat claude,claude-sonnet-5-5,high,arch'
  [ "$RC" = 1 ] && [ -z "$(ls "$ST/plans/$PBID/reviews/2/seats"/*.live.json* 2>/dev/null)" ] \
    || fail "failed round left .live.json files (exit $RC): $(ls "$ST/plans/$PBID/reviews/2/seats" 2>&1)"
}
# Issue 3910. Bug it catches: planlive() double-counted or included activity from a settled seat whose .live.json
# remained on disk, failed to aggregate active multi-seat reads/phase/prefixed recent (<=15) and newest lastOutputAt,
# missed seats/<judge>.out fallback, or prvhalt() left .live.json files behind.
t_planreviewliveaggregate() {
  local sdir listed wt
  pb_setup
  sdir=$ST/plans/$PBID/reviews/1/seats
  wt=$T/$CASE/cards/plans/$PBID.review1
  mkdir -p "$sdir" "$wt" && printf 'hi\n' > "$wt/a.txt"
  jq -cn --argjson p "$$" --arg ps "$(p_started "$$")" \
    '{round: 1, state: "running", pid: $p, pstart: $ps, created: "2026-12-01T00:00:00Z", updated: "2026-12-01T00:00:00Z",
      seats: [{seat: 1, role: "reviewer", cli: "claude", model: "claude-sonnet-5-5", effort: "high", lens: "arch", status: "ok", reason: null},
              {seat: 2, role: "reviewer", cli: "claude", model: "claude-sonnet-5-5", effort: "high", lens: "csp", status: "running", reason: null},
              {seat: 3, role: "judge", cli: "claude", model: "claude-sonnet-5-5", effort: "high", lens: null, status: "running", reason: null}]}' \
    > "$ST/plans/$PBID/reviews/1/round.json"
  # Seat 1 is already settled at $0.25 in spend.jsonl; its stale .live.json must NOT be counted in activity or spend.
  jq -cn --arg p "$PBID" '{plan: $p, review: 1, seat: 1, cli: "claude", model: "claude-sonnet-5-5", effort: "high", usd: 0.25}' > "$ST/plans/spend.jsonl"
  jq -cn '{seat: 1, role: "reviewer", cli: "claude", model: "claude-sonnet-5-5", effort: "high", phase: "reading", reads: 2,
    recent: ["Reading a.txt", "Reading b.txt"], lastOutputAt: "2026-12-01T00:01:00Z",
    usage: {input: 1000000, write: 0, write1h: 0, read: 0, output: 100000}}' > "$sdir/1.live.json"
  # Seat 2 is in-flight with 1000 input + 100 output ($0.003 at sonnet-5-5) and 10 recent entries.
  jq -cn '{seat: 2, role: "reviewer", cli: "claude", model: "claude-sonnet-5-5", effort: "high", phase: "writing", reads: 3,
    recent: [range(10) | "Step \(.)"], lastOutputAt: "2026-12-01T00:02:00Z",
    usage: {input: 1000, write: 0, write1h: 0, read: 0, output: 100}}' > "$sdir/2.live.json"
  # Seat 3 (judge) has no .live.json: fallback reads seats/3.out (1 read + $0.003 at sonnet-5-5).
  printf '%s\n' \
    '{"type":"assistant","message":{"id":"j1","content":[{"type":"tool_use","id":"jt1","name":"Read","input":{"file_path":"a.txt"}}],"usage":{"input_tokens":1000,"cache_creation_input_tokens":0,"cache_read_input_tokens":0,"output_tokens":100}}}' \
    '{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"jt1","content":"ok"}]}}' > "$sdir/3.out"
  TZ=UTC touch -t 202612010003.00 "$sdir/3.out"
  listed=$(loop plan list)
  jq -e '.[0].live | .activity.phase == "writing" and .activity.reads == 4
    and (.activity.recent | length) <= 15
    and (.activity.recent | all(test("^\\[(csp|judge)\\] ") and length <= 80))
    and (.activity.recent | any(startswith("[arch] ")) | not)
    and (.activity.recent | any(startswith("[csp] ")))
    and (.activity.recent | any(startswith("[judge] ")))
    and .lastOutputAt == "2026-12-01T00:03:00Z"
    and ((.usd - 0.256) | fabs) < 0.001' <<<"$listed" >/dev/null \
    || fail "multi-seat + judge fallback live aggregation wrong: $listed"
  # Bug it catches: when seats/3.live.json exists alongside seats/3.out, planlive() either ignored the sidecar's
  # activity/lastOutputAt or skipped planuse() on seats/3.out for the Judge's live spend.
  jq -cn '{seat: 3, role: "judge", cli: "claude", model: "claude-sonnet-5-5", effort: "high", phase: "writing", reads: 5,
    recent: ["Writing verdict"], lastOutputAt: "2026-12-01T00:04:00Z", usage: null}' > "$sdir/3.live.json"
  listed=$(loop plan list)
  jq -e '.[0].live | .activity.phase == "writing" and .activity.reads == 8
    and (.activity.recent | any(. == "[judge] Writing verdict"))
    and (.activity.recent | any(startswith("[arch] ")) | not)
    and .lastOutputAt == "2026-12-01T00:04:00Z"
    and ((.usd - 0.256) | fabs) < 0.001' <<<"$listed" >/dev/null \
    || fail "judge sidecar + .out planuse spend aggregation wrong: $listed"
  # prvhalt() cleans up .live.json and leftover atomic temp files.
  printf '{}' > "$sdir/1.live.json.999"
  jq -c '.pid = 999999 | .pstart = "dead"' "$ST/plans/$PBID/reviews/1/round.json" > "$T/$CASE/r.json" \
    && mv "$T/$CASE/r.json" "$ST/plans/$PBID/reviews/1/round.json"
  loop plan stop "$PBID" --round 1 > "$T/$CASE/stop" 2>&1 || fail "plan stop failed: $(cat "$T/$CASE/stop")"
  [ -z "$(ls "$sdir"/*.live.json* 2>/dev/null)" ] \
    || fail "prvhalt() left .live.json files behind: $(ls "$sdir")"
}
