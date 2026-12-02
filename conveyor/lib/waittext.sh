# SPDX-License-Identifier: Apache-2.0
# How a card session waits for a long command (lib/prompts.sh sources this file). The 4-minute bound is under the 5
# minutes a card session keeps its prompt cache (CLAUDE_CODE_PROMPT_CACHE_TTL, card-settings.json): a turn after a
# longer silence pays for its whole context again. WAITLOOP, the text of the brief's header (header(), lib/prompts.sh),
# checks a background run with a wait loop that ends within that bound. WAITBG, for a session on the claude CLI
# (waittext()), starts it with the Bash tool's run_in_background, which wakes the session when the command ends: one
# turn for the wait, not one each 3 to 4 minutes. That wait is silent, so WAITBG keeps every command, in the
# foreground or the background, under the same bound (`timeout 240`), and RUNBG puts it in place of the header's
# per-test RUNLOOP. Both report a result only from the exit-status file.
RUNLOOP='each under `timeout 600`'
RUNBG='each under `timeout 240`'
WAITLOOP='Never wait on one command for more than 4 minutes. Start anything longer in the background,
still under its own `timeout`, with its output in a file under /tmp and its exit status written to a second file
when it ends, removing any status file an earlier run left first:
`rm -f /tmp/<name>.rc; (timeout 600 <command> > /tmp/<name>.out 2>&1; echo $? > /tmp/<name>.rc) &`. Check it every 3 to 4
minutes with a wait that ends within 4 minutes, on Linux and macOS alike (never `tail --pid`):
`i=0; while [ ! -s /tmp/<name>.rc ] && [ $i -lt 45 ]; do sleep 5; i=$((i + 1)); done`. Report a result only from
the exit-status file: a run with no exit-status file has not ended and is reported as unfinished, never as passed.'
WAITBG='Never let one command run for more than 4 minutes, in the foreground or in the background. Start one that
may take over 2 minutes with the Bash tool'"'"'s `run_in_background`, under `timeout 240`, with its output in a file
under /tmp and its exit status written to a second file when it ends, removing any status file an earlier run left first:
`rm -f /tmp/<name>.rc; timeout 240 <command> > /tmp/<name>.out 2>&1; echo $? > /tmp/<name>.rc`. Then wait for the
notice that it ended: never poll it with a wait loop, `sleep` or `tail`. Report a result only from
the exit-status file: a run with no exit-status file has not ended and is reported as unfinished, never as passed.'
# The prompt a session on <cli> (its seat's agent: claude, codex, opencode, antigravity) is given: on claude, the
# header's WAITLOOP is WAITBG and its RUNLOOP is RUNBG; on any other CLI the prompt is unchanged (session1(),
# lib/session.sh: build, fix and rebase alike, each on its own seat's CLI).
waittext() { # <cli> <prompt>
  local p=$2
  [ "$1" != claude ] || { p=${p//"$WAITLOOP"/"$WAITBG"}; p=${p//"$RUNLOOP"/"$RUNBG"}; }
  printf '%s' "$p"
}
