#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: why the machine is busy (lib/busy.sh): `conveyor.sh why` and `conveyor.sh work` over a fixture process
# tree and card worktrees, and `why` over a real one.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
# The engine folder, as lib.sh sets it: named here too, so the release closure (tools/closure.sh) follows this file's paths.
SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)

# <function> [<argument>...] of lib/busy.sh, given stdin, for the case's main and cards folder.
busyfn() { ( export CONVEYOR_MAIN=$R CONVEYOR_CARDS=$T/$CASE/cards; . "$SRC/conveyor.sh" state-dir > /dev/null && . "$SRC/lib/busy.sh" && . "$SRC/lib/machine.sh" && "$@" ); }

# Two cards of the case's main: c...-5 open (its records name no end, and the loop that made its worktree is this
# shell), in its build step; c...-6 closed (landed). Sets C, the cards folder as the kernel names it.
busycards() {
  setup '[]'
  mkdir -p "$T/$CASE/cards/c20261117T000001-main-5" "$T/$CASE/cards/c20261117T000002-main-6"
  C=$(cd "$T/$CASE/cards" && pwd -P)
  echo '{"step": "build", "at": "2026-11-17T00:00:01Z"}' > "$C/c20261117T000001-main-5.live"
  echo '{"step": "test", "at": "2026-11-17T00:00:02Z"}' > "$C/c20261117T000002-main-6.live"
  jq -cn --argjson p $$ --arg t "$(p_started $$)" '{card: "c20261117T000001-main-5", issue: 5, step: "picked"},
    {card: "c20261117T000001-main-5", issue: 5, step: "worktree", pid: $p, started: $t},
    {card: "c20261117T000002-main-6", issue: 6, step: "worktree", pid: $p, started: $t},
    {card: "c20261117T000002-main-6", issue: 6, step: "landed"}' > "$ST/cards.jsonl"
}

# Bugs: a process was given to no card when it worked outside the worktree (a test worker in /tmp) though its parent
# was the card's; a test of a card's main run (mainrun/<card>.speed) was given to no card, as "mainrun" is no card id; a closed
# card whose worktree was removed under its process lost the process (cwd "<folder> (deleted)"), so a leftover showed
# as no card's, and its stop command left out the card's idle processes; a folder of the cards folder that is no card
# (push, mainrun/machine) or a review's <card>.rv was misread; the groups were not by card and step, heaviest first.
t_busytree() {
  busycards
  local tab out
  tab=$(printf '%s\t%s\t%s\t%s\t%s\n' \
    100 1 3.0 /home 'bash conveyor.sh serve' \
    200 100 50.0 "$C/c20261117T000001-main-5" 'claude -p --model m' \
    201 200 25.0 /tmp 'node tool.js' \
    300 100 90.0 "$C/c20261117T000001-main-5/sub" 'node --test a.test.js' \
    400 1 80.0 "$C/c20261117T000002-main-6 (deleted)" 'node leftover.js' \
    401 400 0.0 / 'tail -f /dev/null' \
    500 1 60.0 /home '/usr/lib/firefox/firefox -new-window' \
    501 1 20.0 / 'node stray.js' \
    600 1 2.0 "$C/c20261117T000001-main-5.rv" 'codex review' \
    700 1 10.0 "$C/push" 'git push' \
    800 1 30.0 "$C/mainrun/c20261117T000002-main-6.speed" 'node --test b.test.js' \
    801 1 7.0 "$C/mainrun/machine" 'node --test c.test.js')
  out=$(busyfn busy_work --json <<<"$tab") || fail "work failed: $out"
  [ "$(jq -c '[.groups[] | [.card[-1:], .step, .closed, .cpu, .stop, [.processes[].pid]]]' <<<"$out")" \
    = '[["5","build",false,165,null,[300,200,201]],["6",null,true,110,"kill 400 401 800",[400,800]]]' ] \
    || fail "the groups are not by card and step, heaviest first, with the closed card's stop command: $(jq -c .groups <<<"$out")"
  [ "$(jq -c '[.other[].pid]' <<<"$out")" = '[500,501,700,801]' ] \
    || fail "the busy work no card owns is not listed, heaviest first: $(jq -c .other <<<"$out")"
  [ "$(jq -c '.groups[0] | [.issue, .project]' <<<"$out")" = '[5,"main"]' ] || fail "the card's issue and project: $(jq -c .groups[0] <<<"$out")"
  out=$(busyfn busy_work <<<"$tab")
  grep -q '^card c20261117T000002-main-6 (issue #6) of main, closed: left over: 110%$' <<<"$out" && grep -q '^  stop them: kill 400 401 800$' <<<"$out" \
    && grep -q '^no card owns:$' <<<"$out" || fail "work's text does not mark the leftover and its stop command: $out"
  out=$(busyfn busy_why 201 --json <<<"$tab") || fail "why 201 failed: $out"
  [ "$(jq -c '.[] | [.card, .issue, .project, .step, .closed, [.parents[].pid]]' <<<"$out")" = '["c20261117T000001-main-5",5,"main","build",false,[200,100]]' ] \
    || fail "why does not give a worker outside the worktree to its parent's card: $out"
  out=$(busyfn busy_why 401 <<<"$tab")
  grep -q 'card c20261117T000002-main-6 (issue #6) of project main, which is closed: it is left over; stop what the card left with: kill 400 401 800$' <<<"$out" \
    || fail "why does not name the closed card of a removed worktree and its stop command: $out"
  out=$(busyfn busy_why firefox <<<"$tab")
  grep -q '^500 /usr/lib/firefox/firefox' <<<"$out" && grep -q '^  no card owns it$' <<<"$out" || fail "why by name: $out"
  [ "$(busyfn busy_why 600 --json <<<"$tab" | jq -c '.[0].card')" = '"c20261117T000001-main-5"' ] || fail "a review's folder beside the worktree is not its card's"
  out=$(busyfn busy_why 999 2>&1 <<<"$tab"); [ $? = 1 ] && grep -q 'no process is 999' <<<"$out" || fail "why of no process: $out"
}

# Bugs: work --json gave each process its CPU alone, so the Board's top consumers showed no RAM, disk I/O or context:
# a process's RAM and disk I/O (busy_table's last two columns) were not read, a card's were not the sums of its busy
# processes' (null when none has one), an open card had no context of its session's last request (its Claude main
# session's last answer, not a subagent's; the last token count of its Codex session file), a closed card had one, or
# a line with no such columns failed or read 0; why --json gained the new fields.
t_busyreadings() {
  busycards
  local x=$T/$CASE/codex/sessions/2026/11/17 tab out
  mkdir -p "$C/c20261117T000003-main-7" "$x"
  jq -cn --argjson p $$ --arg t "$(p_started $$)" '{card: "c20261117T000003-main-7", issue: 7, step: "worktree", pid: $p, started: $t}' >> "$ST/cards.jsonl"
  printf '%s\n' '{"type":"system","subtype":"init"}' \
    '{"type":"assistant","parent_tool_use_id":null,"message":{"usage":{"input_tokens":10,"cache_read_input_tokens":500,"cache_creation_input_tokens":90}}}' \
    '{"type":"assistant","parent_tool_use_id":null,"message":{"usage":{"input_tokens":10,"cache_read_input_tokens":1000,"cache_creation_input_tokens":90}}}' \
    '{"type":"assistant","parent_tool_use_id":"toolu_1","message":{"usage":{"input_tokens":9999,"cache_read_input_tokens":0,"cache_creation_input_tokens":0}}}' \
    > "$C/c20261117T000001-main-5.out"
  printf '%s\n' '{"type":"system","subtype":"init"}' \
    '{"type":"assistant","parent_tool_use_id":null,"message":{"usage":{"input_tokens":1,"cache_read_input_tokens":1,"cache_creation_input_tokens":1}}}' > "$C/c20261117T000002-main-6.out"
  printf '%s\n' '{"type":"thread.started","thread_id":"t-busy"}' > "$C/c20261117T000003-main-7.events"
  printf '%s\n' '{"type":"event_msg","payload":{"type":"token_count","info":{"last_token_usage":{"input_tokens":4000,"cached_input_tokens":1000}}}}' \
    '{"type":"event_msg","payload":{"type":"token_count","info":{"last_token_usage":{"input_tokens":8000,"cached_input_tokens":6000}}}}' > "$x/rollout-2026-11-17T00-00-00-t-busy.jsonl"
  tab=$(printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\n' 200 1 50.0 "$C/c20261117T000001-main-5" 'claude -p' 300.5 1.5 \
    201 200 25.0 /tmp 'node tool.js' 100 - 202 200 30.0 /tmp 'node idle.js' - - \
    400 1 80.0 "$C/c20261117T000002-main-6" 'node leftover.js' 50 2 700 1 10.0 "$C/c20261117T000003-main-7" 'codex exec' 20 0 \
    500 1 60.0 /home 'firefox' 900 4.5; printf '%s\t%s\t%s\t%s\t%s\n' 501 1 20.0 / 'node old.js')
  out=$(CODEX_HOME=$T/$CASE/codex busyfn busy_work --json <<<"$tab") || fail "work failed: $out"
  [ "$(jq -c '[.groups[] | [.card[-1:], .ramMB, .ioMBps, .context, [.processes[] | [.pid, .ramMB, .ioMBps]]]], [.other[] | [.pid, .ramMB, .ioMBps]]' <<<"$out")" \
    = '[["5",400.5,1.5,{"tokens":1100,"cacheHitPct":90.9},[[200,300.5,1.5],[202,null,null],[201,100,null]]],["6",50,2,null,[[400,50,2]]],["7",20,0,{"tokens":8000,"cacheHitPct":75},[[700,20,0]]]]
[[500,900,4.5],[501,null,null]]' ] || fail "work --json of the table with RAM and disk I/O columns: the groups' sums, the processes' and the cards' context are wrong: $out"
  out=$(busyfn busy_why 200 --json <<<"$tab")
  jq -e '.[0] | has("ramMB") or has("ioMBps") or has("context") | not' <<<"$out" > /dev/null || fail "why --json of process 200 gained a field of work's: $out"
}

# Bugs: busy_table gave a process a RAM or disk I/O it did not read (0.0 for every process), of another process or in
# other units; its CPU counted the time of the disk I/O scans too, though it is divided by the look alone, so a busy
# loop read over 100% of one core while /proc was slow to scan. A real run on Linux (macOS reads no disk I/O of a
# process): only the kernel's own /proc files show the form busy_table reads; slowio's grep, which reads the I/O
# counters, is a stand-in that takes 0.3 s and gives the busy loop 2 MB more written in the second scan than the first.
# Bug caught too: busy_table read the character counters (rchar, wchar), not the disk bytes, of /proc/<pid>/io.
t_busykernel() {
  [ -r /proc/self/stat ] || return 0
  setup '[]'
  local p n=$T/$CASE/io out rss cpu ram io
  ( while :; do :; done ) & p=$! # a busy loop of one core, never waited on; killed below
  slowio() { # <seconds>
    # The real grep, with busy_table's own options and pattern, on an io file of the busy loop's: its rchar and
    # wchar (characters, not disk bytes) grow 8 MB, so a counter selector that reads them gives 40.0, not 10.0.
    grep() { local w=1048576 a=() x; [ -e "$n" ] && w=3145728; : > "$n"
      sleep 0.3 # sleep: a slow /proc scan, which the CPU look must not count
      for x in "$@"; do [[ $x == /proc/* ]] || a+=("$x"); done
      printf 'rchar: 0\nwchar: %s\nsyscr: 1\nread_bytes: 1048576\nwrite_bytes: %s\n' "$((w * 4))" "$w" > "$n.io"
      command grep "${a[@]}" "$n.io" | sed "s|^$n.io:|/proc/$p/io:|"; }
    busy_table "$1"
  }
  out=$(busyfn slowio 0.2 | awk -F'\t' -v p="$p" '$1 == p { print $3, $6, $7 }')
  rss=$(awk '/^VmRSS:/ { printf "%.1f", $2 / 1024 }' "/proc/$p/status")
  kill "$p" 2>/dev/null
  read -r cpu ram io <<<"$out"
  awk -v c="$cpu" 'BEGIN { exit !(c ~ /^[0-9]+\.[0-9]$/ && c < 150) }' || fail "busy_table 0.2 gave the busy loop (pid $p) a CPU of '$cpu': the 0.6 s of slow I/O scans were counted in a look of 0.2 s (want under 150%): $out"
  awk -v m="$ram" -v r="$rss" 'BEGIN { d = m - r; exit !(m ~ /^[0-9]+\.[0-9]$/ && m > 0 && d < 0.5 && d > -0.5) }' \
    || fail "busy_table 0.2 gave the busy loop (pid $p) a RAM of '$ram' MB, not its VmRSS of $rss MB: $out"
  # Bug caught too: the 2 MB the second scan reads were divided by the look of 0.2 s (10.0 MB/s), though the two scans
  # are at least 0.5 s apart (0.3 s each, the look between): 4.0 MB/s at most. Under 0.5 would be over 4 s apart.
  awk -v o="$io" 'BEGIN { exit !(o ~ /^[0-9]+\.[0-9]$/ && o <= 4.0 && o >= 0.5) }' \
    || fail "busy_table 0.2 gave the busy loop (pid $p) a disk I/O of '$io' MB/s, not its 2 MB written between two I/O scans at least 0.5 s apart (4.0 at most): $out"
}

# Bug: the card's own engine process (card(), which works in the project's main folder, not the worktree) and what it
# starts there were given to no card, as ownership read only working folders; its worktree record names its pid. A pid
# a closed card's record names, or one that started at another time (a reused pid), owns nothing.
t_busyenginepid() {
  busycards
  local p q r w tab out
  sleep 60 & p=$! # sleep: a stand-in for the open card's engine process, never waited on; killed below
  sleep 60 & q=$! # sleep: a stand-in for a closed card's engine process, never waited on; killed below
  sleep 60 & r=$! # sleep: a stand-in for a reused pid, never waited on; killed below
  jq -cn --argjson p "$p" --arg t "$(p_started "$p")" --argjson q "$q" --arg u "$(p_started "$q")" --argjson r "$r" '
    {card: "c20261117T000001-main-5", issue: 5, step: "worktree", pid: $p, started: $t},
    {card: "c20261117T000002-main-6", issue: 6, step: "worktree", pid: $q, started: $u},
    {card: "c20261117T000003-main-7", issue: 7, step: "worktree", pid: $r, started: "Thu Jan  1 00:00:00 1970"}' >> "$ST/cards.jsonl"
  tab=$(printf '%s\t%s\t%s\t%s\t%s\n' "$p" 1 1.0 "$R" 'bash conveyor.sh run' \
    900 "$p" 1.0 "$R" 'git fetch' "$q" 1 1.0 "$R" 'bash closed' \
    "$r" 1 1.0 "$R" 'bash reused')
  out=$(for w in "$p" 900 "$q" "$r"; do busyfn busy_why "$w" --json <<<"$tab" | jq -c '.[0] | [.card, .step]'; done | tr '\n' ' ')
  kill "$p" "$q" "$r" 2>/dev/null
  [ "$out" = '["c20261117T000001-main-5","build"] ["c20261117T000001-main-5","build"] [null,null] [null,null] ' ] \
    || fail "the card's engine process in the main folder and its child there are not the card's, or a closed card's or a reused pid is: $out"
}

# Bug: why and work read only the cards folder of the project they were run for, so another record's card work on the
# machine (a second project of the host file) was named as no card's.
t_busyrecords() {
  busycards
  local o=$T/$CASE/shop k out
  mkdir -p "$o/conveyor/state" "$T/$CASE/conveyor-cards-shop/c20261117T000003-shop-7" "${XDG_CONFIG_HOME:-$HOME/.config}/conveyor"
  jq -cn --arg a "$R" --arg b "$o" '{records: [{repo: "main", main: $a}, {repo: "shop", main: $b}]}' > "${XDG_CONFIG_HOME:-$HOME/.config}/conveyor/host.json"
  echo conveyor-cards-shop > "$o/conveyor/state/cards-folder"
  k=$(cd "$T/$CASE/conveyor-cards-shop" && pwd -P)
  echo '{"step": "fix"}' > "$k/c20261117T000003-shop-7.live"
  jq -cn --argjson p $$ --arg t "$(p_started $$)" '{card: "c20261117T000003-shop-7", issue: 7, step: "worktree", pid: $p, started: $t}' > "$o/conveyor/state/cards.jsonl"
  out=$(printf '%s\t%s\t%s\t%s\t%s\n' 900 1 40.0 "$k/c20261117T000003-shop-7" 'claude -p' \
    200 1 50.0 "$C/c20261117T000001-main-5" 'claude -p --model m' | busyfn busy_work --json) || fail "work failed: $out"
  [ "$(jq -c '[.groups[] | [.card[-1:], .issue, .project, .step, .closed]], .other' <<<"$out")" = '[["5",5,"main","build",false],["7",7,"shop","fix",false]]
[]' ] || fail "another record's card work is not given to its card and project: $out"
}

# Bug: why read nothing of the machine's own processes (the table: /proc on Linux, ps and lsof on macOS), so it named
# no card for a real worker that works outside its card's worktree.
t_busywhy() {
  busycards
  local p w out
  (cd "$C/c20261117T000001-main-5" && exec bash -c '(cd / && exec sleep 60) & wait') & p=$! # sleep: the worker why reads, alive until it is killed
  for _ in $(seq 50); do w=$(pgrep -P "$p" sleep) && break; sleep 0.1; done
  out=$(loop why "$w" --json); kill "$p" "$w" 2>/dev/null
  [ "$(jq -c '.[0] | [.card, .step, .closed, (.parents[0].pid == '"$p"')]' <<<"$out")" = '["c20261117T000001-main-5","build",false,true]' ] \
    || fail "why does not give the real worker to its parent's card: $out"
}

# Issue 1029: a card's process stopped by a stop signal (state T) read as running, and, using no CPU, work left it out:
# nothing said why the card did not move or that a SIGCONT resumes it; nor for a stopped `serve`, which runs in the
# main checkout and no card owns. A real stopped process in card c...-5's worktree is named stopped, with the command,
# by why and by work, though idle; so is the stopped engine loop.json names, with those no card owns; the card's
# running and missing (fixture pids no process has) ones read as before.
t_busystopped() {
  busycards
  local s r e tab out
  sleep 600 & s=$! # sleep: the stopped process, killed below
  sleep 600 & r=$! # sleep: a running process of the same card, killed below
  sleep 600 & e=$! # sleep: the stopped engine, killed below
  kill -STOP "$s" "$e"
  jq -cn --argjson p "$e" --arg t "$(p_started "$e")" '{pid: $p, started: $t}' > "$ST/loop.json"
  tab=$(printf '%s\t%s\t%s\t%s\t%s\n' "$s" 1 0.0 "$C/c20261117T000001-main-5" 'claude -p' "$r" 1 0.0 "$C/c20261117T000001-main-5" 'node idle.js' \
    200 1 50.0 "$C/c20261117T000001-main-5" 'claude -p --model m' "$e" 1 0.0 "$R" 'bash conveyor.sh serve')
  out=$(busyfn busy_why "$s" <<<"$tab"; busyfn busy_why "$r" <<<"$tab"; busyfn busy_work --json <<<"$tab"; busyfn busy_work <<<"$tab")
  kill -CONT "$s" "$e"; kill "$s" "$r" "$e"
  [ "$(grep -c 'stopped (state T)' <<<"$out")" = 3 ] || fail "why and work do not name the stopped processes alone: $out"
  grep -qxF "  stopped (state T): \`kill -CONT $s\` resumes it" <<<"$out" || fail "why does not name the stopped process and its command: $out"
  grep -qxF "    stopped (state T): \`kill -CONT $s\` resumes it" <<<"$out" || fail "work does not name the stopped process and its command: $out"
  grep -qE "^    the engine of .+ is stopped \(state T\): \`kill -CONT $e\` resumes it$" <<<"$out" || fail "work does not name the stopped engine and its command: $out"
  [ "$(grep '^{' <<<"$out" | jq -c '[[.groups[].processes[] | [.pid, .stopped]], [.other[] | [.pid, .stopped, (.engine | type)]]]')" = "[[[200,false],[$s,true]],[[$e,true,\"string\"]]]" ] \
    || fail "work does not list the idle stopped process with its card and the stopped engine with no card, or lists the idle running one: $out"
}

# Issue 2650: lib/machine.sh read MACH (set only by lib/pick.sh) at source time, so `why` and `work`, which source
# machine.sh and not pick.sh, failed with "MACH: unbound variable". Through the dispatcher: busyfn sources the libs
# itself, so only the command's own source list shows the bug.
t_busywhysource() {
  setup '[]'
  local out
  out=$(loop why 1 2>&1) || fail "conveyor.sh why 1 failed: $out"
  [[ $out != *'unbound variable'* ]] || fail "conveyor.sh why 1: want no unbound variable, got $out"
}
t_busyworksource() {
  setup '[]'
  local out
  out=$(loop work --json 2>&1) || fail "conveyor.sh work --json failed: $out"
  [[ $out != *'unbound variable'* ]] && jq -e '.groups | type == "array"' <<<"$out" > /dev/null \
    || fail "conveyor.sh work --json: want its JSON and no unbound variable, got $out"
}
