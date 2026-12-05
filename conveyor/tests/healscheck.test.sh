#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: `conveyor.sh heals check` and `heals check stop` (healscheck(), lib/healscheck.sh), the check of each
# open self-heals entry against main that drops the fixed ones. Each case runs the command itself: the check is a
# runner in the background that the command starts, and what is under test is that runner's steps, record and marks.
# The cases of healscheck1203() (lib/healsrejudge.sh), the one-time mark of the 3 Dec 2026 check's fixed entries, call it.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/heals.sh"
pagesays_healscheck() { tr '\n' ' ' < "$SRC/../$1" | tr -s ' ' | grep -qF -- "$2" || fail "$1 does not say \"$2\": $3"; } # <page> <text> <what the run showed>

# Main with src/d.txt and .claude/settings.json committed on 2026-01-01, and six open entries h-a to h-f, each naming
# src/<x>.txt, all listed on 2026-02-01 but h-d, listed at <time of h-d>. The stub claude answers each entry its prompt
# names from $STUB/<haiku | sonnet>.answers: Haiku calls h-a, h-b and h-c OPEN, h-d and h-e FIXED and h-f UNSURE;
# Sonnet calls h-d FIXED and h-e and h-f OPEN. Each prompt is kept as $STUB/asked.<model>.<pid>, and a copy that holds
# .claude/settings.json is noted in $STUB/settings-seen. With $STUB/hold.<model>, a call of that model signals the
# event up and waits on that pipe, which nothing writes, until it is ended. With $STUB/fail.<model>, a call of that
# model gives an error result with its usage (a limit reached) and exits 1.
hcsetup() { # <time of h-d>
  local x
  setup '[]'
  mkdir -p "$R/src" "$R/.claude" && echo d > "$R/src/d.txt" && echo '{}' > "$R/.claude/settings.json" && git -C "$R" add -f src/d.txt .claude/settings.json \
    && GIT_AUTHOR_DATE=2026-01-01T00:00:00Z GIT_COMMITTER_DATE=2026-01-01T00:00:00Z git -C "$R" commit -qm 'd' || fail "main's src/d.txt could not be committed"
  for x in a b c d e f; do
    jq -cn --arg x "$x" --arg t "$1" '{id: "h-\($x)", time: (if $x == "d" then $t else "2026-02-01T00:00:00Z" end), card: "c1-7", issue: 7, repo: "r", area: null,
      finding: "[P2] src/\($x).txt:1 the \($x) count is off", why: "w", effect: "self-heals", from: "review"}'
  done > "$ST/selfheals.jsonl"
  printf '%s\n' 'h-a OPEN: src/a.txt:1 still adds one.' 'h-b OPEN: src/b.txt:1 still adds one.' 'h-c OPEN: src/c.txt:1 still adds one.' \
    'h-d FIXED: src/d.txt:1 counts once now.' 'h-e FIXED: src/e.txt:1 looks fixed.' 'h-f UNSURE: src/f.txt:1 is unclear.' > "$STUB/haiku.answers"
  printf '%s\n' 'h-d FIXED: src/d.txt:1 counts each line once (Sonnet).' 'h-e OPEN: src/e.txt:1 still adds one (Sonnet).' 'h-f OPEN: src/f.txt:1 still adds one (Sonnet).' > "$STUB/sonnet.answers"
  # stub: a claude session that answers by entry id, as the check's prompt names them, so each verdict is known
  cat > "$STUB/build" <<'EOF'
case " $* " in *" --model claude-haiku-5-5 "*) m=haiku ;; *" --model claude-sonnet-5-5 "*) m=sonnet ;; *) exit 9 ;; esac
cp "$STUB/brief" "$STUB/asked.$m.$$"
[ ! -e .claude/settings.json ] || echo "$m" >> "$STUB/settings-seen"
[ ! -p "$STUB/hold.$m" ] || { echo up > "$STUB/up"; read -r _ < "$STUB/hold.$m"; }
[ ! -e "$STUB/fail.$m" ] || { jq -cn '{type: "result", is_error: true, result: "limit reached", usage: {input_tokens: 2000000, cache_creation_input_tokens: 0, cache_read_input_tokens: 0, output_tokens: 100000}}'; exit 1; }
a=$(grep -oE '^h-[a-z]+' "$STUB/brief" | while read -r i; do grep "^$i " "$STUB/$m.answers"; done)
jq -cn --arg r "$a" '{type: "result", is_error: false, result: $r, usage: {input_tokens: 2000000, cache_creation_input_tokens: 0, cache_read_input_tokens: 0, output_tokens: 100000}}'
exit 0
EOF
}
# <d>/late.sh, for the runner's BASH_ENV: a `wait` that, at the runner's first `wait -n`, lets each call end and be
# reaped and then returns as bash 5.1 does (127, its variable unset), and notes that in <d>/late. It is read once in a
# shell: a BASH_ENV of tools/sh-accel/load.sh sources the BASH_ENV it found (this file) after its own load, and the two
# would source each other until bash runs out of stack.
hclatewait() { # <d>
  printf '%s\n' '[ -z "${hclate:-}" ] || return 0' "hclate='$1/late'" "${BASH_ENV:+. '$BASH_ENV'}" '[ "${0##*/}" != conveyor.sh ] || [ "${1:-}" != heals ] || wait() {' \
    '  if [ "${1:-}" = -n ] && [ ! -e "$hclate" ]; then : > "$hclate"; local x; for x in "${@:4}"; do builtin wait "$x"; done; unset "$3"; return 127; fi' \
    '  builtin wait "$@"' '}' > "$1/late.sh"
}
hcasked() { cat "$STUB"/asked."$1".* 2>/dev/null | grep -oE '^h-[a-z]+' | sort | paste -sd' ' -; } # <model>: the entries its calls were asked about
hcrun() { # the check, and its runner's end: it holds the check's lock until it has written its record
  loop heals check > "$T/$CASE/run.out" 2>&1; RC=$?
  [ "$RC" = 0 ] || fail "heals check did not start (exit $RC): $(cat "$T/$CASE/run.out")"
  flock -w 60 "$ST/healscheck.lock" true || fail "the check's runner did not end within 60 s: $(cat "$ST/healscheck.log" 2>&1)"
}

# The Done-when case. Bug it catches: Haiku's FIXED alone dropped an entry, Sonnet was asked about an entry Haiku
# called OPEN, the entry Sonnet called fixed and whose file changed stayed on the list or left it without its check's
# why, the others got no verdict, or the copy the models read held the project's settings file. And the record kept no
# open split by model (models.<k>.open), so the Board's Still open lost an entry a batch card took later.
t_healscheck() {
  local rec
  hcsetup 2025-12-01T00:00:00Z
  hcrun
  [ "$(hcasked haiku)" = 'h-a h-b h-c h-d h-e h-f' ] && [ "$(hcasked sonnet)" = 'h-d h-e h-f' ] \
    || fail "Haiku was not asked about h-a to h-f, and Sonnet about h-d, h-e and h-f alone: haiku $(hcasked haiku), sonnet $(hcasked sonnet)"
  [ "$(heals '[.id, .check.verdict, .check.by] | join(":")' | paste -sd' ' -)" = 'h-a:open:haiku h-b:open:haiku h-c:open:haiku h-e:open:sonnet h-f:open:sonnet' ] \
    || fail "the list after the check is not h-a to h-c open by Haiku and h-e and h-f open by Sonnet: $(cat "$ST/selfheals.jsonl"); the record: $(cat "$ST/healscheck.json" "$ST/healscheck.log" 2>&1)"
  [ "$(jq -c 'select(.id == "h-d") | [.dropped.why, .check.why, (.check | has("verdict"))]' "$ST/healsdropped.jsonl" 2>&1)" = '["fixed","src/d.txt:1 counts each line once (Sonnet).",false]' ] \
    || fail "h-d, Sonnet's fixed with its file changed after it was listed, is not dropped as fixed with Sonnet's why: $(cat "$ST/healsdropped.jsonl" 2>&1)"
  rec=$(jq -c --arg h "$(git -C "$R" rev-parse HEAD)" '[.state, .sha == $h, .counts, .models.haiku.entries, .models.sonnet.entries, .models.haiku.open, .models.sonnet.open, [.steps[] | [.name, .done, .of]],
    (.usd | numbers > 0), (.models.haiku.usd | numbers > 0), (.models.sonnet.usd | numbers > 0), has("pid")]' "$ST/healscheck.json" 2>&1)
  [ "$rec" = '["done",true,{"fixedDropped":1,"fixedUnchanged":0,"open":5,"unsure":0},6,3,3,2,[["haiku",6,6],["sonnet",3,3],["files",1,1]],true,true,true,false]' ] \
    || fail "the check's record is not done on main's head with its counts, steps and dollars: $rec, of $(cat "$ST/healscheck.json")"
  grep -cF -- '-p --model claude-sonnet-5-5 --permission-mode default --tools Read,Grep,Glob --setting-sources  --strict-mcp-config --no-session-persistence --output-format json' "$STUB/sessions" | grep -qx 1 \
    || fail "Sonnet was not called once, read-only with no settings and JSON output: $(cat "$STUB/sessions")"
  [ ! -e "$STUB/settings-seen" ] || fail "the copy of main the models read held .claude/settings.json: $(cat "$STUB/settings-seen")"
  pagesays_healscheck docs/cards.md 'Haiku alone never drops an entry.' "h-e, which Haiku called fixed and Sonnet open, stayed on the list"
}

# The same answers, with h-d's file unchanged since it was listed, and Sonnet calling h-e FIXED too, its src/e.txt on
# main since before h-e was listed. Then the owner's two answers to such a mark: `heals fixed h-d` and `heals check keep
# h-e`. Bug it catches: a fixed entry whose file did not change was dropped, or stayed with no mark for the owner to
# read; `heals fixed` dropped an entry the check did not mark fixed-unchanged (h-a, open), left the marked one on the
# list, or dropped it with no reason fixed or without its check; `heals check keep` left the mark, lost the check's
# why, or marked an entry again that it had already cleared.
t_healscheckunchanged() {
  local h
  hcsetup 2026-06-01T00:00:00Z
  echo e > "$R/src/e.txt" && git -C "$R" add src/e.txt && GIT_AUTHOR_DATE=2026-01-01T00:00:00Z GIT_COMMITTER_DATE=2026-01-01T00:00:00Z git -C "$R" commit -qm 'e' \
    && printf '%s\n' 'h-d FIXED: src/d.txt:1 counts each line once (Sonnet).' 'h-e FIXED: src/e.txt:1 counts once (Sonnet).' 'h-f OPEN: src/f.txt:1 still adds one (Sonnet).' > "$STUB/sonnet.answers" || fail "main's src/e.txt could not be committed"
  h=$(git -C "$R" rev-parse HEAD)
  hcrun
  [ "$(heals 'select(.id == "h-d") | [.check.verdict, .check.file, .check.why, .check.sha == "'"$h"'"]' 2>&1)" = '["fixed-unchanged","src/d.txt","src/d.txt:1 counts each line once (Sonnet).",true]' ] \
    && ! grep -q '"h-d"' "$ST/healsdropped.jsonl" 2>/dev/null \
    || fail "h-d, Sonnet's fixed with its file unchanged since it was listed, is not on the list marked fixed-unchanged: $(cat "$ST/selfheals.jsonl")"
  [ "$(jq -c .counts "$ST/healscheck.json")" = '{"fixedDropped":0,"fixedUnchanged":2,"open":4,"unsure":0}' ] \
    || fail "the check's counts are not 2 fixed-unchanged and 4 open: $(cat "$ST/healscheck.json")"
  pagesays_healscheck docs/commands.md 'A fixed entry whose file did not change stays on the list, marked `fixed-unchanged`' "h-d stayed marked fixed-unchanged"
  loop heals fixed h-d h-a > "$T/$CASE/fixed.out" 2>&1; RC=$?
  [ "$RC" = 2 ] && grep -qF 'no open entry marked fixed-unchanged h-a; nothing dropped' "$T/$CASE/fixed.out" && [ "$(heals .id | paste -sd' ' -)" = 'h-a h-b h-c h-d h-e h-f' ] \
    || fail "heals fixed h-d h-a, h-a open, was not refused whole (exit $RC): $(cat "$T/$CASE/fixed.out") $(cat "$ST/selfheals.jsonl")"
  loop heals fixed h-d > "$T/$CASE/fixed.out" 2>&1; RC=$?
  [ "$RC" = 0 ] && [ "$(jq -c 'select(.id == "h-d") | [.dropped.why, .check.verdict, .check.why, .check.file]' "$ST/healsdropped.jsonl" 2>&1)" = '["fixed","fixed-unchanged","src/d.txt:1 counts each line once (Sonnet).","src/d.txt"]' ] \
    && [ "$(heals .id | paste -sd' ' -)" = 'h-a h-b h-c h-e h-f' ] \
    || fail "heals fixed h-d did not move h-d to the dropped record as fixed with its check (exit $RC): $(cat "$T/$CASE/fixed.out") $(cat "$ST/healsdropped.jsonl" 2>&1)"
  loop heals check keep h-e > "$T/$CASE/keep.out" 2>&1; RC=$?
  [ "$RC" = 0 ] && [ "$(heals 'select(.id == "h-e") | [.check.verdict, .check.why, .check.sha == "'"$h"'"]' 2>&1)" = '["kept","src/e.txt:1 counts once (Sonnet).",true]' ] \
    || fail "heals check keep h-e did not set h-e's verdict kept with the rest of its check (exit $RC): $(cat "$T/$CASE/keep.out") $(cat "$ST/selfheals.jsonl")"
  loop heals check keep h-e > "$T/$CASE/keep.out" 2>&1; RC=$?
  [ "$RC" = 2 ] && [ "$(heals 'select(.id == "h-e") | .check.verdict')" = 'kept' ] \
    || fail "heals check keep h-e, already kept, was not refused (exit $RC): $(cat "$T/$CASE/keep.out")"
  pagesays_healscheck docs/commands.md '`heals check keep <id>...` clears' "heals check keep h-e set kept"
}

# A stop while Haiku reads. Bug it catches: a second check started while one ran (two checks writing the one list), its
# refusal did not say when the running one started, or the stop dropped or marked entries, called Sonnet, or left the
# record running.
t_healscheckstop() {
  local evp was
  hcsetup 2025-12-01T00:00:00Z
  mkfifo "$STUB/hold.haiku" && ev_pipe up && ln -s "$evp" "$STUB/up" || fail "the stub's pipes could not be made"
  was=$(cat "$ST/selfheals.jsonl")
  loop heals check > "$T/$CASE/run.out" 2>&1; RC=$?
  [ "$RC" = 0 ] && ev_wait up 60 || fail "heals check did not start Haiku's call (exit $RC): $(cat "$T/$CASE/run.out") $(cat "$ST/healscheck.log" 2>&1)"
  loop heals check > "$T/$CASE/again.out" 2>&1; RC=$?
  [ "$RC" = 2 ] && grep -qF "a self-heals check is running, started $(jq -r .started "$ST/healscheck.json")" "$T/$CASE/again.out" \
    || fail "a second heals check while one runs was not refused (exit 2) with the running one's start time (exit $RC): $(cat "$T/$CASE/again.out")"
  pagesays_healscheck docs/commands.md 'a second `heals check` exits 2 and gives the start time of the check that runs' "the second start exited 2 with the start time"
  loop heals check stop > "$T/$CASE/stop.out" 2>&1; RC=$?
  [ "$RC" = 0 ] && [ "$(jq -c '[.state, (.ended | type), has("pid")]' "$ST/healscheck.json")" = '["stopped","string",false]' ] \
    || fail "heals check stop during Haiku's call did not leave the record stopped (exit $RC): $(cat "$T/$CASE/stop.out") $(cat "$ST/healscheck.json")"
  [ "$(cat "$ST/selfheals.jsonl")" = "$was" ] && [ ! -s "$ST/healsdropped.jsonl" ] && [ -z "$(hcasked sonnet)" ] \
    || fail "the stopped check changed the list, dropped an entry or asked Sonnet: $(cat "$ST/selfheals.jsonl") $(cat "$ST/healsdropped.jsonl" 2>&1) sonnet: $(hcasked sonnet)"
}

# Thirteen entries, so Haiku reads two groups; its answer gives h-k no line and h-l two (OPEN and FIXED), and Sonnet's
# gives h-l none, and h-m `FIXED` with no sentence (src/m.txt is not on main, so a fixed h-m would leave the list).
# Bug it catches: a group past the first was not asked, an entry with no verdict or two from Haiku kept Haiku's or was
# not sent to Sonnet, one Sonnet gave none for was dropped or left with no mark, or a verdict with no evidence dropped
# h-m.
t_healscheckgroups() {
  local x
  hcsetup 2026-02-01T00:00:00Z
  for x in g h i j k l m; do heals 'select(.id == "h-a")' | jq -c --arg x "$x" '.id = "h-\($x)" | .finding = "[P2] src/\($x).txt:1 the \($x) count is off"'; done >> "$ST/selfheals.jsonl"
  for x in a b c d e f g h i j l; do echo "h-$x OPEN: src/$x.txt:1 still adds one."; done > "$STUB/haiku.answers"
  printf '%s\n' 'h-l FIXED: src/l.txt:1 looks fixed.' 'h-m FIXED: src/m.txt:1 looks fixed.' >> "$STUB/haiku.answers"
  printf '%s\n' 'h-k UNSURE: src/k.txt:1 is unclear (Sonnet).' 'h-m FIXED' > "$STUB/sonnet.answers"
  hcrun
  [ "$(grep -c -- '--model claude-haiku-5-5' "$STUB/sessions")" = 2 ] && [ "$(hcasked sonnet)" = 'h-k h-l h-m' ] \
    || fail "Haiku was not called twice for 13 entries, or Sonnet not asked about h-k, h-l and h-m alone: $(cat "$STUB/sessions"); sonnet $(hcasked sonnet)"
  [ "$(heals 'select(.id | IN("h-j", "h-k", "h-l", "h-m")) | [.id, .check.verdict, .check.by, .check.why] | join(":")' | paste -sd'|' -)" \
    = 'h-j:open:haiku:src/j.txt:1 still adds one.|h-k:unsure:sonnet:src/k.txt:1 is unclear (Sonnet).|h-l:unsure:sonnet:Sonnet gave no verdict|h-m:unsure:sonnet:Sonnet gave no verdict' ] \
    && [ "$(jq -c '[.counts, [.steps[] | [.done, .of]]]' "$ST/healscheck.json")" = '[{"fixedDropped":0,"fixedUnchanged":0,"open":10,"unsure":3},[[13,13],[3,3],[0,0]]]' ] \
    || fail "h-j, h-k, h-l and h-m are not open by Haiku, unsure by Sonnet and unsure with no verdict (twice), with 10 open and 3 unsure: $(cat "$ST/selfheals.jsonl" "$ST/healscheck.json")"
}

# Main's .claude is a link to a folder outside the repository that holds settings files. Bug it catches: the copy of
# main was made by removing its settings files after the archive was unpacked, which removed them through the link.
t_healscheckclaudelink() {
  local d=$T/$CASE/outside
  hcsetup 2026-02-01T00:00:00Z
  mkdir -p "$d" && echo '{"a": 1}' > "$d/settings.json" && echo '{"b": 1}' > "$d/settings.local.json" \
    && git -C "$R" rm -rq .claude && ln -s "$d" "$R/.claude" && git -C "$R" add -f .claude && git -C "$R" commit -qm 'link' \
    || fail "main's .claude could not be made a link"
  hcrun
  [ "$(cat "$d/settings.json" "$d/settings.local.json" 2>&1)" = $'{"a": 1}\n{"b": 1}' ] && [ "$(jq -r .state "$ST/healscheck.json")" = 'done' ] \
    || fail "the check with main's .claude a link to $d removed the settings files there, or did not end done: $(ls -A "$d") $(cat "$ST/healscheck.json")"
}

# Bash 5.1 can take a call that ended off its job table before the check's `wait -n` sees it: that wait then returns
# 127 with its variable unset. The runner here (through BASH_ENV, read before conveyor.sh's code) has a `wait` that,
# at its first `wait -n`, lets each call end and be reaped and then returns as bash 5.1 does, as this host's bash may
# be later than 5.1. Bug it catches: the unset variable ended the runner (set -u) with its record left running, or
# the reaped call's verdicts were lost.
t_healschecklate() {
  local d=$T/$CASE
  hcsetup 2025-12-01T00:00:00Z
  hclatewait "$d"
  BASH_ENV=$d/late.sh hcrun
  [ -e "$d/late" ] || fail "the check's runner did not call wait -n through the stand-in: $(cat "$ST/healscheck.log" 2>&1)"
  [ "$(jq -c '[.state, .counts, [.steps[] | .done]]' "$ST/healscheck.json")" = '["done",{"fixedDropped":1,"fixedUnchanged":0,"open":5,"unsure":0},[6,3,1]]' ] \
    || fail "a call taken off the job table before wait -n saw it did not leave the check done with all its verdicts: $(cat "$ST/healscheck.json" "$ST/healscheck.log" 2>&1)"
}

# A running record whose pid is now another live process (the machine restarted, and the pid was used again).
# Bug it catches: `heals check stop` took the live pid for the check's runner and sent that process TERM.
t_healscheckstoppid() {
  local s
  setup '[]'
  sleep 300 & s=$! # sleep: a stand-in for the process that now holds the old runner's pid; ended below
  jq -cn --argjson p "$s" '{id: "old", state: "running", pid: $p, pidStarted: "Thu Jan  1 00:00:00 2026", started: "2026-11-01T00:00:00Z"}' > "$ST/healscheck.json"
  loop heals check stop > "$T/$CASE/stop.out" 2>&1; RC=$?
  kill -0 "$s" 2>/dev/null && [ "$RC" = 2 ] || { kill "$s" 2>/dev/null; wait "$s" 2>/dev/null; fail "heals check stop sent TERM to pid $s, which started after the record's runner (exit $RC): $(cat "$T/$CASE/stop.out")"; }
  kill "$s"; wait "$s" 2>/dev/null; return 0
}

# The Board's Stop check names the run its first click confirmed; another check, started from the CLI since, runs now.
# Bugs it catches: `heals check stop <id>` stopped whichever check ran, not only the run the owner confirmed; a refused
# stop of a well-formed id also printed the usage line; a stop that names the running check did not stop it.
t_healscheckstopother() {
  local s w
  setup '[]'
  sleep 300 & s=$! # sleep: a stand-in for the runner of check b0b0b0b0b0b0, alive with its recorded start; ended below
  jq -cn --argjson p "$s" --arg t "$(p_started "$s")" '{id: "b0b0b0b0b0b0", state: "running", pid: $p, pidStarted: $t, started: "2026-11-01T00:00:00Z"}' > "$ST/healscheck.json"
  loop heals check stop a0a0a0a0a0a0 > "$T/$CASE/stop.out" 2>&1; RC=$?
  kill -0 "$s" 2>/dev/null && [ "$RC" = 2 ] && grep -q b0b0b0b0b0b0 "$T/$CASE/stop.out" && ! grep -q usage "$T/$CASE/stop.out" \
    || { kill "$s" 2>/dev/null; wait "$s" 2>/dev/null; fail "heals check stop a0a0a0a0a0a0 stopped check b0b0b0b0b0b0, did not name it, or printed usage (exit $RC): $(cat "$T/$CASE/stop.out")"; }
  loop heals check stop 'a0a0;x' > "$T/$CASE/bad.out" 2>&1; RC=$?
  kill -0 "$s" 2>/dev/null && [ "$RC" = 2 ] && grep -q usage "$T/$CASE/bad.out" \
    || { kill "$s" 2>/dev/null; wait "$s" 2>/dev/null; fail "heals check stop 'a0a0;x' (no run id) was not refused with usage (exit $RC): $(cat "$T/$CASE/bad.out")"; }
  loop heals check stop b0b0b0b0b0b0 > "$T/$CASE/own.out" 2>&1; RC=$?
  [ "$RC" = 0 ] || kill -KILL "$s" 2>/dev/null # a refused stop: end the stand-in (137, not the TERM's 143) so wait returns
  wait "$s"; w=$? # a stop's TERM ends the stand-in (143); the stop returns only after it sent the TERM
  [ "$RC" = 0 ] && [ "$w" = 143 ] || fail "heals check stop b0b0b0b0b0b0 did not stop the check that runs, b0b0b0b0b0b0 (exit $RC, runner $w): $(cat "$T/$CASE/own.out")"
}

# Haiku's call gives an error result with its usage (a limit reached). Bug it catches: the failed call's cost was
# left out of the record's dollars, or the failed check changed the list.
t_healscheckerror() {
  local was
  hcsetup 2025-12-01T00:00:00Z
  : > "$STUB/fail.haiku"; was=$(cat "$ST/selfheals.jsonl")
  hcrun
  [ "$(jq -c '[.state, (.reason | test("haiku call of group 1 of 1")), (.models.haiku.usd | numbers > 0), (.usd | numbers > 0)]' "$ST/healscheck.json" 2>&1)" = '["failed",true,true,true]' ] \
    || fail "the check whose Haiku call failed with usage is not failed with that call's dollars: $(cat "$ST/healscheck.json")"
  [ "$(cat "$ST/selfheals.jsonl")" = "$was" ] && [ ! -s "$ST/healsdropped.jsonl" ] || fail "the failed check changed the list: $(cat "$ST/selfheals.jsonl")"
}

# Eleven entries, so Haiku reads two groups at once, and both its calls give an error result with usage (a limit
# reached) and end before the runner reads the first (the stand-in `wait` of hclatewait). Bug it catches: the runner
# priced only the first failed group and ended the other without reading its usage, so the record's dollars were less
# than the check spent.
t_healscheckerrorboth() {
  local d=$T/$CASE x want
  hcsetup 2025-12-01T00:00:00Z
  for x in g h i j k; do heals 'select(.id == "h-a")' | jq -c --arg x "$x" '.id = "h-\($x)"'; done >> "$ST/selfheals.jsonl"
  : > "$STUB/fail.haiku"; hclatewait "$d"
  BASH_ENV=$d/late.sh hcrun
  # The two groups' dollars as the engine prices them: each failed call's output read by healscheckusage().
  for x in 0 1; do jq -cn '{type: "result", is_error: true, result: "limit reached", usage: {input_tokens: 2000000, cache_creation_input_tokens: 0, cache_read_input_tokens: 0, output_tokens: 100000}}' > "$d/haiku.$x.out"; done
  fx_in '. "$SRC/lib/healscheck.sh" && healscheckusage "'"$d"'" haiku 0 claude-haiku-5-5 && healscheckusage "'"$d"'" haiku 1 claude-haiku-5-5 && jq -s . "'"$d"'/haiku.steps" | stepsusd'
  want=$(tail -n 1 "$T/$CASE/run.out")
  [ -e "$d/late" ] && [ "$(grep -c -- '--model claude-haiku-5-5' "$STUB/sessions")" = 2 ] && [ "$RC" = 0 ] && jq -e 'numbers > 0' <<<"$want" > /dev/null \
    || fail "two Haiku calls did not both end before the runner read the first, or two calls' dollars could not be priced (exit $RC): $(cat "$STUB/sessions" "$T/$CASE/run.out" 2>&1)"
  [ "$(jq -c --argjson w "$want" '[.state, .models.haiku.usd == $w]' "$ST/healscheck.json" 2>&1)" = '["failed",true]' ] \
    || fail "the check whose two Haiku calls both failed with usage is not failed with both calls' dollars ($want): $(cat "$ST/healscheck.json")"
}

# Sonnet's answer gives a bare verdict in bold, `**h-d FIXED**`, for h-d, whose file is not on main. Bug it catches:
# the reader took the closing `**` as the verdict's sentence, so a FIXED with no evidence would drop h-d.
t_healscheckbold() {
  local d=$T/$CASE
  setup '[]'
  jq -cn '{id: "h-d", finding: "[P2] src/d.txt:1 the d count is off"}' > "$d/sonnet.0.in" \
    && jq -cn --arg r '**h-d FIXED**' '{type: "result", is_error: false, result: $r}' > "$d/sonnet.0.out" || fail "the group's files could not be written"
  fx_in '. "$SRC/lib/healscheck.sh" && healscheckread "'"$d"'" sonnet 0 && echo "verdicts:$(cat "'"$d"'/sonnet.v")"'
  [ "$RC" = 0 ] && [ "$(tail -n 1 "$T/$CASE/run.out")" = 'verdicts:' ] \
    || fail "the bare bold verdict **h-d FIXED** gave h-d a verdict with no evidence (exit $RC): $(cat "$T/$CASE/run.out")"
}

# Sonnet's answer marks two verdicts as uncertain, `h-d FIXED? I could not verify this.` and `h-e FIXED ? Maybe.`, and
# gives h-f a well-formed one. Bug it catches: the reader took FIXED as a prefix of `FIXED?` (and the `?` as the start of
# its sentence), so an uncertain answer read as FIXED and dropped the entry if its file changed. h-g's well-formed reason
# starts with a dotfile path: a reader that wants a letter first lost its verdict. h-h answers `FIXED?` and then a
# well-formed FIXED: a reader that drops the malformed line before it counts answers read one FIXED, not two. h-i's
# reason starts with bold text and h-j's with a Markdown link: a reader that wants a letter, digit or backtick first
# lost both verdicts. h-k's reason starts with a single quote and h-l's with a curly quote: a reader that keeps a list
# of marks a reason may start with lost both verdicts. h-m answers `FIXED : ? I could not verify this.`: a reader
# whose colon after the space is optional started the sentence at that colon and read the uncertain answer as FIXED.
# h-n's well-formed `FIXED : src/n.txt:1 ...` keeps its verdict.
t_healscheckunsurefixed() {
  local d=$T/$CASE
  setup '[]'
  jq -cn '{id: "h-d", finding: "[P2] src/d.txt:1 d"}, {id: "h-e", finding: "[P2] src/e.txt:1 e"}, {id: "h-f", finding: "[P2] src/f.txt:1 f"},
      {id: "h-g", finding: "[P2] .claude/g.sh:1 g"}, {id: "h-h", finding: "[P2] src/h.txt:1 h"}, {id: "h-i", finding: "[P2] src/i.txt:1 i"},
      {id: "h-j", finding: "[P2] src/j.txt:1 j"}, {id: "h-k", finding: "[P2] src/k.txt:1 k"}, {id: "h-l", finding: "[P2] src/l.txt:1 l"},
      {id: "h-m", finding: "[P2] src/m.txt:1 m"}, {id: "h-n", finding: "[P2] src/n.txt:1 n"}' > "$d/sonnet.0.in" \
    && jq -cn --arg r $'h-d FIXED? I could not verify this.\nh-e FIXED ? Maybe.\nh-f FIXED: src/f.txt no longer has the count.\nh-g FIXED: .claude/g.sh:1 now checks the resolved path.\nh-h FIXED? I could not verify this.\nh-h FIXED: src/h.txt:1 now counts once.\nh-i FIXED: **src/i.txt:1** now rejects it.\nh-j OPEN: [src/j.txt:1](src/j.txt) still has it.\nh-k OPEN: \'src/k.txt:1\' still has it.\nh-l OPEN: “src/l.txt:1” still has it.\nh-m FIXED : ? I could not verify this.\nh-n FIXED : src/n.txt:1 now counts once.' '{type: "result", is_error: false, result: $r}' > "$d/sonnet.0.out" \
    || fail "the group's files could not be written"
  fx_in '. "$SRC/lib/healscheck.sh" && healscheckread "'"$d"'" sonnet 0 && echo "verdicts:$(jq -r .id "'"$d"'/sonnet.v" | paste -sd, -)"'
  [ "$RC" = 0 ] && [ "$(tail -n 1 "$T/$CASE/run.out")" = 'verdicts:h-f,h-g,h-i,h-j,h-k,h-l,h-n' ] \
    || fail "the answer 'h-d FIXED? ...' / 'h-e FIXED ? Maybe.' / 'h-f FIXED: src/f.txt ...' / 'h-g FIXED: .claude/g.sh:1 ...' / 'h-h FIXED? ...' then 'h-h FIXED: src/h.txt:1 ...' / 'h-i FIXED: **src/i.txt:1** ...' / 'h-j OPEN: [src/j.txt:1](src/j.txt) ...' / \"h-k OPEN: 'src/k.txt:1' ...\" / 'h-l OPEN: <curly-quoted src/l.txt:1> ...' / 'h-m FIXED : ? ...' / 'h-n FIXED : src/n.txt:1 ...' did not give verdicts to h-f, h-g, h-i, h-j, h-k, h-l and h-n alone (exit $RC): $(cat "$T/$CASE/run.out")"
}

# No list at all, and the record of an earlier check that says running though its runner is gone (the machine
# restarted). Bug it catches: the stale record refused the start, or an empty list called a model or did not end done.
t_healscheckempty() {
  hcsetup 2026-02-01T00:00:00Z
  rm -f "$ST/selfheals.jsonl"
  echo '{"id": "old", "state": "running", "pid": 999999999, "started": "2026-11-01T00:00:00Z"}' > "$ST/healscheck.json"
  hcrun
  [ ! -e "$STUB/sessions" ] && [ ! -e "$ST/selfheals.jsonl" ] && [ "$(jq -c '[.state, (.id != "old"), .counts.open, [.steps[].of]]' "$ST/healscheck.json")" = '["done",true,0,[0,0,0]]' ] \
    || fail "a check of no list after a stale running record did not end done with no call and no list made: $(cat "$ST/healscheck.json" "$STUB/sessions" 2>&1)"
}

# The dropped record of healscheck1203()'s cases: h-a (with an older check's mark), h-b and h-c dropped by hand, h-d
# expired. Its copy is kept as $T/$CASE/before.
hc1203drop() {
  jq -cn '{id: "h-a", finding: "a", dropped: {time: "2026-12-03T20:00:00Z", why: "dropped"}, check: {run: "c1", verdict: "fixed-unchanged", why: "old"}},
    {id: "h-b", finding: "b", dropped: {time: "2026-12-03T20:00:01Z", why: "dropped"}}, {id: "h-c", finding: "c", dropped: {time: "2026-12-03T20:00:02Z", why: "dropped"}},
    {id: "h-d", finding: "d", dropped: {time: "2026-11-01T00:00:00Z", why: "expired"}}' > "$ST/healsdropped.jsonl" && cp "$ST/healsdropped.jsonl" "$T/$CASE/before" \
    || fail "the dropped record could not be written"
}
# The Done-when case: of the three entries dropped by hand, h-a and h-b are in the check's file and become fixed with
# its run, their dropped time and the line's why; h-c (not in the file), h-d (in it, but expired, not dropped) and the
# file's h-z (no such record) change nothing. A second turn, with a file that now names h-c, changes nothing.
# Bug it catches: a hand drop the check found fixed stays a hand drop (no reason, not fixed on main), the mark
# touches a record that is not a hand drop, or a later turn marks entries again.
t_healscheck1203() {
  setup '[]'; hc1203drop
  jq -cn '{id: "h-a", file: "a.sh", why: "A fixed"}, {id: "h-b", file: null, why: "B fixed"}, {id: "h-d", file: "d.sh", why: "D"}, {id: "h-z", file: "z.sh", why: "Z"}' > "$ST/healscheck-20261203-fixed.jsonl"
  fx_in 'healscheck1203'
  [ "$RC" = 0 ] && [ -e "$ST/healscheck-20261203.done" ] \
    && [ "$(jq -c 'select(.id == "h-a" or .id == "h-b") | [.id, .dropped, .check]' "$ST/healsdropped.jsonl" | paste -sd' ' -)" = '["h-a",{"time":"2026-12-03T20:00:00Z","why":"fixed"},{"run":"check-20261203","time":"2026-12-03T20:00:00Z","why":"A fixed"}] ["h-b",{"time":"2026-12-03T20:00:01Z","why":"fixed"},{"run":"check-20261203","time":"2026-12-03T20:00:01Z","why":"B fixed"}]' ] \
    && [ "$(jq -c 'select(.id == "h-c" or .id == "h-d")' "$ST/healsdropped.jsonl")" = "$(jq -c 'select(.id == "h-c" or .id == "h-d")' "$T/$CASE/before")" ] \
    || fail "the first turn did not mark h-a and h-b alone fixed by the check (exit $RC): $(cat "$ST/healsdropped.jsonl" "$T/$CASE/run.out" 2>&1)"
  cp "$ST/healsdropped.jsonl" "$T/$CASE/after"
  echo '{"id": "h-c", "file": "c.sh", "why": "C fixed"}' >> "$ST/healscheck-20261203-fixed.jsonl"
  fx_in 'healscheck1203'
  [ "$RC" = 0 ] && cmp -s "$ST/healsdropped.jsonl" "$T/$CASE/after" \
    || fail "a second turn after the mark changed the dropped record (exit $RC): $(cat "$ST/healsdropped.jsonl" "$T/$CASE/run.out" 2>&1)"
}

# Odd files for healscheck1203(): none, one with a line that is not {id, file, why} (a blank line 2), and an empty one.
# Bug it catches: a missing file wrote the mark (a file put there later is never read); a bad line marked entries
# or the mark, or failed with no line named; an empty file never wrote the mark.
t_healscheck1203odd() {
  setup '[]'; hc1203drop
  fx_in 'healscheck1203'
  [ "$RC" = 0 ] && [ ! -e "$ST/healscheck-20261203.done" ] && cmp -s "$ST/healsdropped.jsonl" "$T/$CASE/before" \
    || fail "with no file, the turn changed the record or wrote the mark (exit $RC): $(cat "$ST/healsdropped.jsonl" "$T/$CASE/run.out" 2>&1)"
  printf '%s\n' '{"id": "h-a", "file": "a.sh", "why": "A fixed"}' '' '{"id": "h-b", "why": "B fixed"}' > "$ST/healscheck-20261203-fixed.jsonl"
  fx_in 'healscheck1203'
  [ "$RC" = 1 ] && grep -q 'healscheck-20261203-fixed.jsonl line 2 is not {id, file, why}' "$T/$CASE/run.out" \
    && [ ! -e "$ST/healscheck-20261203.done" ] && cmp -s "$ST/healsdropped.jsonl" "$T/$CASE/before" \
    || fail "a file with a blank line 2 did not fail naming line 2 with nothing changed (exit $RC): $(cat "$ST/healsdropped.jsonl" "$T/$CASE/run.out" 2>&1)"
  : > "$ST/healscheck-20261203-fixed.jsonl"
  fx_in 'healscheck1203'
  [ "$RC" = 0 ] && [ -e "$ST/healscheck-20261203.done" ] && cmp -s "$ST/healsdropped.jsonl" "$T/$CASE/before" \
    || fail "an empty file did not write the mark with nothing changed (exit $RC): $(cat "$ST/healsdropped.jsonl" "$T/$CASE/run.out" 2>&1)"
}
