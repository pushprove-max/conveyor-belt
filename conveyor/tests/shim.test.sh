#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 300
# Engine cases: commands run through shim.sh, from an install or a marketplace plugin copy (its fixture, service_start
# and coderepo: install.test.sh).
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/install.sh"
# The engine folder, as lib.sh sets it: named here too, so the release closure (tools/closure.sh) follows this file's paths.
SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)

# Bugs: a command run through shim.sh from an install takes the install's version folder, read-only and with no .git,
# as the project: git prints `fatal:` and its state folder is made inside the install, so `control` fails; or the shim
# drops the main checkout its caller names.
t_shimmain() {
  setup '[]'; local c=0123456789abcdef0123456789abcdef01234567 v o=$T/$CASE/other out
  v=$T/$CASE/data/conveyor/versions/$c; trap 'chmod -R u+w "$T/$CASE"' EXIT
  mkdir -p "$v" && copy_engine "$v/conveyor" --with-tests && cp "$SRC/../shim.sh" "$v/" && chmod -R a-w "$v" && cp -a "$R" "$o" \
    || fail "the fixture install could not be made"
  tune --arg c "$c" '.plugin.commit = $c'
  shim() { (cd "$R" && exec env -u CLAUDE_PROJECT_DIR -u CONVEYOR_CARDS -u CONVEYOR_MAIN XDG_DATA_HOME="$T/$CASE/data" "$@" bash "$v/shim.sh" conveyor/conveyor.sh control hold 1 2>&1); }
  # sd <checkout>: its state folder, as the engine finds it; held <checkout>: the issues its control record holds.
  sd() { CONVEYOR_MAIN=$1 bash "$SRC/conveyor.sh" state-dir; }
  held() { jq -c .held "$(sd "$1")/control.json"; }
  [ "$(sd "$R")" != "$(sd "$o")" ] || fail "the two checkouts share a state folder: $(sd "$R")"
  out=$(shim) && [ "$(held "$R")" = '[1]' ] || fail "the hold through the shim did not reach the project's state folder: $out"
  ! grep -q 'fatal:' <<<"$out" || fail "the shim's command ran git in the version folder: $out"
  out=$(shim CONVEYOR_MAIN="$o") && [ "$(held "$o")" = '[1]' ] \
    || fail "the shim did not keep the caller's CONVEYOR_MAIN: $out"
}

# Bug (issue 1907): a lane made before the pack named the plugin, and never moved to newer main, has a pack of its own
# with no plugin commit or follow; the shim read it and turned the lane off, so the research lane's start ("pins no
# Conveyor Belt commit") and the fast lane's start ("guards are off") gave no lane text. A lane (each of its two signs:
# CONVEYOR_LANE, or protocol.allow never in its worktree config) reads the main checkout's pack, which follows main.
t_shimlanepack() {
  setup '[]'; local c=0123456789abcdef0123456789abcdef01234567 v rw=$T/$CASE/research fw=$T/$CASE/fast out want
  export XDG_DATA_HOME=$T/$CASE/data XDG_CONFIG_HOME=$T/$CASE/config XDG_STATE_HOME=$T/$CASE/state
  v=$XDG_DATA_HOME/conveyor/versions/$c
  mkdir -p "$v" && copy_engine "$v/conveyor" --with-tests && cp "$SRC/../shim.sh" "$v/" \
    && git -C "$R" worktree add -q --detach "$rw" && git -C "$R" worktree add -q --detach "$fw" \
    && git -C "$R" config extensions.worktreeConfig true && git -C "$fw" config --worktree protocol.allow never \
    || fail "the install and the two lane worktrees could not be made"
  tune '.plugin = {follow: "main"}'
  # The engine this machine took of main; the look is fresh, so the shim starts no take beside the call.
  jq -n --arg c "$c" '{commit: $c}' > "$R/.git/conveyor-engine.json" && touch "$R/.git/conveyor-engine.look"
  # Each lane's own pack, at its old commit: the project's pack before it named the plugin.
  jq 'del(.plugin)' "$R/.conveyor/project.json" > "$STUB/old.json" && mkdir -p "$rw/.conveyor" "$fw/.conveyor" \
    && cp "$STUB/old.json" "$rw/.conveyor/project.json" && cp "$STUB/old.json" "$fw/.conveyor/project.json" \
    || fail "the lanes' old packs could not be written"
  # The research lane's start hook as its settings run it (lanes/research.sh create).
  research() { (cd "$rw" && echo '{}' | env -u CONVEYOR_MAIN -u CONVEYOR_HOOK CLAUDE_PROJECT_DIR="$rw" CONVEYOR_LANE=research \
    CONVEYOR_FOREMAN_DIR="$T/$CASE/rld" bash "$v/shim.sh" conveyor/lanes/research.sh start 2>&1); }
  out=$(research) || fail "the research lane $rw with an old pack did not start: $out"
  for want in '# Research lane: you research and report' 'reports/<today, YYYY-MM-DD>' "$v/conveyor/lanes/research-file <title>" "--tell '<message>'"; do
    grep -qF -- "$want" <<<"$out" || fail "the start of the research lane $rw with an old pack lacks $want: $out"
  done
  # The plugin's SessionStart hook in the fast lane, as hooks/hooks.json runs it.
  out=$(jq -cn --arg d "$fw" '{session_id: "fast-1907", source: "compact", transcript_path: "", cwd: $d}' \
    | (cd "$fw" && env -u CONVEYOR_MAIN CLAUDE_PROJECT_DIR="$fw" CLAUDE_PLUGIN_ROOT="$v" CONVEYOR_HOOK=1 CONVEYOR_PIN=1 \
      bash "$v/shim.sh" conveyor/foreman/foreman.sh start --rules-apart 2>&1))
  grep -qF 'lane fast tell' <<<"$out" || fail "the start of the fast lane $fw with an old pack does not name lane fast tell: $out"
  ! grep -qF 'guards are off' <<<"$out" || fail "the start of the fast lane $fw with an old pack says the guards are off: $out"
  # With the main checkout's pack naming no plugin either, the lane is still refused, and says why.
  tune 'del(.plugin)'
  out=$(research) && fail "the research lane $rw ran with no pack naming the plugin: $out"
  [ "$out" = "conveyor: this project pins no Conveyor Belt commit; run /conveyor-belt:setup" ] \
    || fail "the research lane $rw with no pack naming the plugin did not say why it stopped: $out"
}

# Bugs: from a marketplace install, the engine runs from a folder in no git checkout (Claude Code's plugin copy, which
# setup runs) or from a version folder; the main checkout was looked up there for every command but a few, so git
# printed `fatal: not a git repository` and the empty answer became the folder `/` (`mkdir: cannot create directory
# '//conveyor'`): retry queued no card. Every command run from the plugin copy also printed it, reading the commit it
# runs. The fixture: the project's main checkout, a verified install of the commit it pins, and the plugin copy, with
# shim.sh at its top and no .git, apart from both.
t_shimmarket() {
  service_start; tune --arg c "$A" '.plugin.commit = $c'
  local p=$T/$CASE/plugins/cache/m/conveyor-belt/1.1.1 n=$T/$CASE/nogit x i=6 err=$T/$CASE/err out
  mkdir -p "$p" "$n" && copy_engine "$p/conveyor" --with-tests && ln -s "$SRC/../.claude" "$p/.claude" && cp "$SRC/../shim.sh" "$p/" \
    && ! git -C "$p" rev-parse --git-dir >/dev/null 2>&1 && ! git -C "$n" rev-parse --git-dir >/dev/null 2>&1 \
    || fail "the plugin copy, in no git checkout, could not be made"
  for x in 7 8 9; do
    jq -cn --argjson i "$x" '{card: "c\($i)", issue: $i, step: "blocked", time: "2026-03-01T00:02:00Z", tokens: {claude: 0, codex: 0}, result: "blocked", sha: "", reason: "build: failed"}' >> "$ST/cards.jsonl"
  done
  # run <folder> <conveyor.sh, or shim.sh and its path> <arg>...: the command as a user runs it there, its stderr in $err.
  run() { (cd "$1" && exec env -u CLAUDE_PROJECT_DIR -u CONVEYOR_CARDS -u CONVEYOR_MAIN HOME="$T/$CASE/home" bash "${@:2}" 2>"$err"); }
  # The plugin's shim, the plugin copy's conveyor.sh (as /conveyor-belt:setup runs it) and the install's (docs/setup.md).
  for x in "$p/shim.sh conveyor/conveyor.sh" "$p/conveyor/conveyor.sh" "$V/$A/conveyor/conveyor.sh"; do
    i=$((i + 1))
    # shellcheck disable=SC2086 # the shim and its path are two words
    out=$(run "$R" $x retry "$i") && jq -se --argjson i "$i" 'any(.issue == $i)' "$ST/retried.jsonl" >/dev/null \
      || fail "retry $i through $x did not queue the card: $out $(cat "$err")"
    ! grep -q 'not a git repository' "$err" || fail "retry through $x ran git outside the project's checkout: $(cat "$err")"
  done
  # Each command the plugin's setup runs from the plugin copy; their outcomes here (no virtualenv, no answers) are not
  # what is tested, only that none reads git outside a checkout.
  for x in setup doctor install-service board; do
    run "$R" "$p/conveyor/conveyor.sh" "$x" >/dev/null
    ! grep -q 'not a git repository' "$err" || fail "$x from the plugin copy ran git outside the project's checkout: $(cat "$err")"
  done
  # The plugin copy has no commit to pin and no origin to clone: each says so, naming its folder, with no git error.
  tune 'del(.plugin)'; x=$(cd "$p/conveyor" && pwd -P) # the engine's folder as it names itself, its links followed
  # The machine's routes are set already (setup asks them while none is), so setup goes on to the pin.
  local h=$XDG_CONFIG_HOME/conveyor/host.json; mkdir -p "${h%/*}" && { [ -s "$h" ] || echo '{}' > "$h"; } \
    && jq '. + {claudeProxy: {kind: "subscription"}, codexProxy: {kind: "subscription"}}' "$h" > "$h.new" && mv "$h.new" "$h" || fail "the host file"
  run "$R" "$p/conveyor/conveyor.sh" setup --fast-lane no --research-lane no --survey no --matt-skills no --pin >/dev/null && fail "setup --pin from the plugin copy did not fail"
  [ "$(cat "$err")" = "conveyor: the pin could not be written: $x is in no git checkout, so its commit cannot be read" ] \
    || fail "setup --pin from the plugin copy did not say why it wrote no pin: $(cat "$err")"
  run "$R" "$p/conveyor/conveyor.sh" install "$B" >/dev/null && fail "install from the plugin copy did not fail"
  [ "$(cat "$err")" = "conveyor: $x is in no git checkout with an origin to clone" ] \
    || fail "install from the plugin copy did not say why it cloned nothing: $(cat "$err")"
  tune --arg c "$A" '.plugin.commit = $c'
  # Called in a folder in no git checkout, the lookup has no answer: the command stops at once and names that folder.
  run "$n" "$V/$A/conveyor/conveyor.sh" retry 7 >/dev/null && fail "retry in a folder in no git checkout did not fail"
  [ "$(cat "$err")" = "conveyor: the project's main checkout cannot be found: $(cd "$n" && pwd) is in no git checkout; run conveyor.sh in the project's checkout, or name it in CONVEYOR_MAIN" ] \
    || fail "the empty lookup did not stop with its message alone: $(cat "$err")"
}

# The shim's cache fixture: the installs C1 and C2, each with a probe.sh that prints its commit; a jq on PATH that
# writes each of its runs to $T/$CASE/jq.log and then runs the real jq; and $T/$CASE/shm as /dev/shm.
shc_setup() {
  setup '[]'; local c j
  C1=1111111111111111111111111111111111111111 C2=2222222222222222222222222222222222222222
  export XDG_DATA_HOME=$T/$CASE/data; VS=$XDG_DATA_HOME/conveyor/versions; j=$(type -P jq) || fail "no jq program on PATH"
  for c in "$C1" "$C2"; do
    mkdir -p "$VS/$c" && printf '#!/bin/sh\necho %s\n' "$c" > "$VS/$c/probe.sh" && chmod +x "$VS/$c/probe.sh" || fail "the install $c"
  done
  # stub: jq that counts its runs, to show that a warm call runs none
  mkdir -p "$T/$CASE/jqbin" "$T/$CASE/shm" && printf '#!/bin/sh\necho "$*" >> "%s"\nexec "%s" "$@"\n' "$T/$CASE/jq.log" "$j" > "$T/$CASE/jqbin/jq" \
    && chmod +x "$T/$CASE/jqbin/jq" || fail "the jq stub"
}
# shc <checkout> [<var>=<value>...]: shim.sh probe.sh run in that checkout, its stdout and stderr; jq.log emptied first.
shc() {
  : > "$T/$CASE/jq.log"
  (cd "$1" && exec env -u CONVEYOR_MAIN -u CONVEYOR_PIN -u CONVEYOR_LANE -u CONVEYOR_HOOK CLAUDE_PROJECT_DIR="$1" PATH="$T/$CASE/jqbin:$PATH" \
    CONVEYOR_TEST_SHM="$T/$CASE/shm" "${@:2}" bash "$SRC/../shim.sh" probe.sh 2>&1 < /dev/null)
}
# old <file>...: written long ago. A cache file's time is the second its call began, so a pack written in that same
# second is newer than it and the next call reads the pack again: the cases that want a warm call set the pack back.
old() { touch -t 200001010000 "$@"; }

# Bugs it catches: each hook call ran jq on the pack, several times for each tool call; a cached commit outlived a
# pack that names another commit, an install that is gone, or its 30 seconds.
t_shimcachehit() {
  shc_setup; local out f t
  tune --arg c "$C1" '.plugin.commit = $c'; old "$R/.conveyor/project.json"
  out=$(shc "$R") && [ "$out" = "$C1" ] && [ -s "$T/$CASE/jq.log" ] || fail "the first call did not read the pack and run $C1: $out"
  out=$(shc "$R") && [ "$out" = "$C1" ] && [ ! -s "$T/$CASE/jq.log" ] \
    || fail "the warm call did not run $C1 with no jq: $out; jq ran: $(cat "$T/$CASE/jq.log")"
  f=("$T/$CASE/shm/conveyor-shim.$EUID"/*); [ "${#f[@]}" = 1 ] && [ -f "${f[0]}" ] || fail "not one cache file in $T/$CASE/shm: ${f[*]}"
  tune --arg c "$C2" '.plugin.commit = $c'
  out=$(shc "$R") && [ "$out" = "$C2" ] || fail "the call after the pack named $C2 ran on the cached commit: $out"
  old "$R/.conveyor/project.json"; shc "$R" >/dev/null
  out=$(shc "$R") && [ "$out" = "$C2" ] && [ ! -s "$T/$CASE/jq.log" ] || fail "the call after $C2 was cached did not run it with no jq: $out"
  mv "$VS/$C2" "$VS/gone" || fail "the install $C2 could not be moved away"
  out=$(shc "$R") && fail "the call ran with the install $C2 gone: $out"
  [ "$out" = "conveyor: the project's Conveyor commit $C2 is not installed; run /conveyor-belt:setup" ] && [ -s "$T/$CASE/jq.log" ] \
    || fail "the call with the install $C2 gone did not read the pack again and say so: $out"
  mv "$VS/gone" "$VS/$C2" && shc "$R" >/dev/null || fail "the install $C2 could not be put back"
  # The time in the cache file: 5 seconds ago it is used, 31 seconds ago it is not.
  for t in 5 31; do
    { echo $((EPOCHSECONDS - t)); sed -n '2,$p' "${f[0]}"; } > "$T/$CASE/cache.new" && mv "$T/$CASE/cache.new" "${f[0]}" || fail "the cache file"
    out=$(shc "$R") && [ "$out" = "$C2" ] || fail "the call with a cache file of $t seconds did not run $C2: $out"
    if [ "$t" = 5 ]; then [ ! -s "$T/$CASE/jq.log" ] || fail "a cache file of 5 seconds was not used"
    else [ -s "$T/$CASE/jq.log" ] || fail "a cache file of 31 seconds was used, the pack not read again"; fi
  done
}

# Bugs it catches: a following project's warm call ran on the engine cached before a take wrote a new engine record,
# or started no take of main once a minute when its call used the cache.
t_shimcachefollow() {
  shc_setup; local out e=$R/.git/conveyor-engine.json fifo=$T/$CASE/fifo
  tune '.plugin = {follow: "main"}' && jq -n --arg c "$C1" '{commit: $c}' > "$e" && old "$R/.conveyor/project.json" "$e" \
    && touch "$R/.git/conveyor-engine.look" || fail "the following pack and its engine record"
  out=$(shc "$R") && [ "$out" = "$C1" ] || fail "the first call did not run the engine record's $C1: $out"
  out=$(shc "$R") && [ "$out" = "$C1" ] && [ ! -s "$T/$CASE/jq.log" ] || fail "the warm call did not run $C1 with no jq: $out"
  jq -n --arg c "$C2" '{commit: $c}' > "$e" || fail "the engine record"
  out=$(shc "$R") && [ "$out" = "$C2" ] || fail "the call after the engine record named $C2 ran on the cached commit: $out"
  old "$e"; shc "$R" >/dev/null
  # C2's take waits on a FIFO, so the check of jq.log below sees no jq of the take's log, which comes after it.
  mkfifo "$fifo" && mkdir -p "$VS/$C2/conveyor" \
    && printf '#!/bin/sh\necho "$*" > "%s"\nread x < "%s"\n' "$T/$CASE/took" "$fifo" > "$VS/$C2/conveyor/conveyor.sh" || fail "the take stub"
  touch -t 200001010000 "$R/.git/conveyor-engine.look"
  out=$(shc "$R") && [ "$out" = "$C2" ] && [ ! -s "$T/$CASE/jq.log" ] || fail "the warm call with an old look did not run $C2 with no jq: $out"
  [ -n "$(find "$R/.git/conveyor-engine.look" -mmin -1)" ] || fail "the warm call with an old look did not look again"
  timeout "$(loadlimit 30)" sh -c 'echo go > "$1"' _ "$fifo" || fail "the warm call with an old look started no take"
  [ "$(cat "$T/$CASE/took")" = take ] || fail "the take started was not a take: $(cat "$T/$CASE/took")"
  # A poll: the take runs detached from the shim, which has ended, and writes its log after the FIFO's stub returns;
  # nothing signals that write, and the case must not end while the take still runs.
  wait_until '[ -s "$R/.git/conveyor-engine.log" ]' 'ls -la "$R/.git"' || fail "the take beside the warm call kept no log"
}

# Bugs it catches: a lane (CONVEYOR_LANE) reads the main checkout's pack, and a cache shared with the same checkout
# without the lane ran the lane on the checkout's own pack, or the checkout on the lane's; a fast lane sealed after a
# warm call (protocol.allow never: it reads the main checkout's pack) kept running on its own pack's cached commit.
t_shimcachelane() {
  shc_setup; local w=$T/$CASE/lane out i
  tune --arg c "$C1" '.plugin.commit = $c'
  git -C "$R" worktree add -q --detach "$w" && mkdir -p "$w/.conveyor" \
    && jq --arg c "$C2" '.plugin.commit = $c' "$R/.conveyor/project.json" > "$w/.conveyor/project.json" \
    && old "$R/.conveyor/project.json" "$w/.conveyor/project.json" || fail "the worktree with its own pack"
  for i in cold warm; do
    out=$(shc "$w") && [ "$out" = "$C2" ] || fail "the $i call in $w with no lane did not run its own pack's $C2: $out"
    [ "$i" = cold ] || [ ! -s "$T/$CASE/jq.log" ] || fail "the warm call in $w with no lane ran jq"
    out=$(shc "$w" CONVEYOR_LANE=research) && [ "$out" = "$C1" ] || fail "the $i call in $w as lane research did not run the main pack's $C1: $out"
    [ "$i" = cold ] || [ ! -s "$T/$CASE/jq.log" ] || fail "the warm call in $w as lane research ran jq"
  done
  # The worktree sealed as a fast lane (lib/lane.sh laneseal), both packs older than its warm cache file.
  git -C "$R" config extensions.worktreeConfig true && git -C "$w" config --worktree protocol.allow never || fail "the seal of $w"
  out=$(shc "$w") && [ "$out" = "$C1" ] || fail "the call in $w after its seal as a fast lane did not run the main pack's $C1: $out"
}

# Bug it catches: the cache folder made first by another user, or one other users can write in, let them put or swap a
# cache file that names another commit or checkout, and the shim ran it. A folder this user owns but others can write
# in stands for the other user's folder, as a case cannot make a folder of another user.
t_shimcacheowner() {
  shc_setup; local d=$T/$CASE/shm/conveyor-shim.$EUID f out
  tune --arg c "$C1" '.plugin.commit = $c'; old "$R/.conveyor/project.json"
  shc "$R" >/dev/null; f=("$d"/*); [ -f "${f[0]}" ] || fail "the first call kept no cache file in $d"
  # A planted entry, of now, that names C2 and another main checkout.
  printf '%s\n' "$EPOCHSECONDS" "$C2" "$T/$CASE/other" 0 > "${f[0]}" && chmod 777 "$d" || fail "the planted entry"
  out=$(shc "$R") && [ "$out" = "$C1" ] && [ -s "$T/$CASE/jq.log" ] \
    || fail "the call ran a cache entry in $d that other users can write in: $out"
  [ "$(sed -n 2p "${f[0]}")" = "$C2" ] || fail "the call wrote its cache file into $d that other users can write in"
}

# Bugs it catches: on macOS (no /dev/shm) the cache was never kept, or kept outside TMPDIR; a bash with no
# EPOCHSECONDS stopped the shim (set -u) or never used the cache.
t_shimcacheplaces() {
  shc_setup; local out d=$T/$CASE/tmp/conveyor-shim.$EUID f t
  tune --arg c "$C1" '.plugin.commit = $c'; old "$R/.conveyor/project.json"; mkdir -p "$T/$CASE/tmp"
  shc "$R" CONVEYOR_TEST_SHM="$T/$CASE/none" TMPDIR="$T/$CASE/tmp" >/dev/null
  out=$(shc "$R" CONVEYOR_TEST_SHM="$T/$CASE/none" TMPDIR="$T/$CASE/tmp") && [ "$out" = "$C1" ] && [ ! -s "$T/$CASE/jq.log" ] \
    || fail "with no /dev/shm the warm call did not run $C1 with no jq: $out"
  f=("$d"/*); [ -f "${f[0]}" ] && [ -z "$(ls -A "$T/$CASE/shm")" ] || fail "with no /dev/shm the cache was not kept in TMPDIR: $(ls -R "$T/$CASE/tmp")"
  # The shim sourced by a bash with EPOCHSECONDS unset, as a bash before 5.0 has none; its own cache folder.
  noepoch() {
    : > "$T/$CASE/jq.log"
    (cd "$R" && exec env -u CONVEYOR_MAIN -u CONVEYOR_PIN -u CONVEYOR_LANE -u CONVEYOR_HOOK CLAUDE_PROJECT_DIR="$R" PATH="$T/$CASE/jqbin:$PATH" \
      CONVEYOR_TEST_SHM="$T/$CASE/shm" bash -c 'unset EPOCHSECONDS; . "$0" probe.sh' "$SRC/../shim.sh" 2>&1 < /dev/null)
  }
  noepoch >/dev/null
  out=$(noepoch) && [ "$out" = "$C1" ] && [ ! -s "$T/$CASE/jq.log" ] || fail "with no EPOCHSECONDS the warm call did not run $C1 with no jq: $out"
  f=("$T/$CASE/shm/conveyor-shim.$EUID"/*); t=$(head -n 1 "${f[0]}")
  [[ $t =~ ^[0-9]+$ ]] && [ $((EPOCHSECONDS - t)) -ge 0 ] && [ $((EPOCHSECONDS - t)) -lt 30 ] \
    || fail "with no EPOCHSECONDS the cache file's time is not now: $t"
}

# Bug it catches (issue 2556): with core.fsmonitor on in the checkout and its monitor hung, the guard hook's
# `git ls-files` (its tracked roots, read for a command that names a path) waited on the monitor past the hook's 30 s
# limit, and Claude Code blocked the call with no reason. Here core.fsmonitor names a hook that never answers; the
# guard, run through the shim as hooks/hooks.json runs it, must answer (refuse a shell write to a tracked folder) in
# its limit with the monitor never asked. Once with no GIT_CONFIG_* pairs, once with the user's own pair turning the
# monitor on: the shim's pair goes after it and wins.
t_shimnofsmonitor() {
  shc_setup; local mon=$T/$CASE/monitor d cmd in out rc v i
  tune --arg c "$C1" '.plugin.commit = $c'
  # The install holds the guard, its parts and the engine part it sources, no more.
  mkdir -p "$VS/$C1/.claude" "$VS/$C1/conveyor/lib" && cp -a "$SRC/../.claude/hooks" "$VS/$C1/.claude/" \
    && cp "$SRC/lib/portable.sh" "$VS/$C1/conveyor/lib/" || fail "the install of the guard"
  # A tracked folder of the checkout: a shell write into it is code, which the guard refuses.
  d=src; mkdir -p "$R/$d" && echo x > "$R/$d/a" && git -C "$R" add "$d" \
    && git -C "$R" -c user.name=t -c user.email=t@example.com commit -qm "$d" || fail "the tracked folder $d"
  # The monitor holds none of the call's streams; timeout ends the guard's process group, it and its git too.
  printf '#!/bin/sh\necho $$ >> "%s.pids"\nexec sleep 600 < /dev/null > /dev/null 2>&1\n' "$mon" > "$mon" || fail "the hung monitor" # sleep: the monitor that never answers; nothing waits for it to end
  chmod +x "$mon" && git -C "$R" config core.fsmonitor "$mon" || fail "the hung monitor"
  SHIM_MONPIDS=$mon.pids; trap 'kill $(cat "$SHIM_MONPIDS" 2>/dev/null) 2>/dev/null' EXIT
  cmd="cp $d/a $d/b" in=$(jq -cn --arg c "$cmd" '{session_id: "s1", hook_event_name: "PreToolUse", tool_name: "Bash", tool_input: {command: $c}}')
  # The global git config a test run gives (GIT_CONFIG_GLOBAL, lib/testgit.sh), here the case's own: it sends git's
  # trace2 events to $tr. Only the GIT_CONFIG_* pairs are taken off the guard's run. Bug it catches: the case took
  # GIT_CONFIG_GLOBAL off too, so the guard's git read the host's ~/.gitconfig and wrote no trace.
  local -x GIT_CONFIG_GLOBAL=$T/$CASE/gitconfig; local tr=$T/$CASE/trace2
  git config -f "$GIT_CONFIG_GLOBAL" trace2.eventTarget "$tr" || fail "the case's global git config"
  local -a unset=() kept=(); for v in $(compgen -e | grep -E '^GIT_CONFIG_(COUNT|KEY_[0-9]+|VALUE_[0-9]+|PARAMETERS)$'); do unset+=(-u "$v"); done
  for i in 0 1; do
    ((i == 0)) || kept=(GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=core.fsmonitor "GIT_CONFIG_VALUE_0=$mon")
    : > "$mon.pids"; rm -f "$tr"
    out=$(cd "$R" && exec env "${unset[@]}" -u CONVEYOR_MAIN -u CONVEYOR_PIN -u CONVEYOR_LANE CLAUDE_PROJECT_DIR="$R" CONVEYOR_HOOK=1 \
      CONVEYOR_TEST_SHM="$T/$CASE/shm" CONVEYOR_HOOK_FIRE_LOG="$T/$CASE/fire.jsonl" "${kept[@]}" \
      timeout "$(loadlimit 30)" bash "$SRC/../shim.sh" .claude/hooks/bash-guardrails.sh 2>&1 <<<"$in"); rc=$?
    [ ! -s "$mon.pids" ] || fail "the guard's git asked the monitor (pairs given: ${kept[*]:-none}), input $in: rc $rc, $out"
    [ "$rc" = 2 ] && [[ $out == *"BLOCKED: an in-place write to $d/b"* ]] \
      || fail "the guard did not refuse in its limit (pairs given: ${kept[*]:-none}), input $in: rc $rc (124: timed out), $out"
    [ -s "$tr" ] || fail "the guard's git did not read the global config GIT_CONFIG_GLOBAL=$GIT_CONFIG_GLOBAL (pairs given: ${kept[*]:-none}), input $in: no trace at $tr"
  done
}
