#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 30
# shim.sh (waitercheck, checked) and a Foreman claimed on an engine that writes no index of marked sessions.
# Bug: once the project's pin moved to an engine with marks.sh, the shim ended each `waiter.sh --check` hook of that
# session, as it had no index file, so its dead waiter was not started again until the turn ended. Also (newhook)
# shim.sh and a plugin hook that the pinned commit, installed, does not have.
# The shim runs from this checkout on stand-in version folders, as its choice of engine is the behaviour under test.
set -uo pipefail
SRC=$(cd "$(dirname "$0")" && pwd -P)
ROOT=$(cd "$SRC/../.." && pwd -P)
B=$(mktemp -d) || exit 1
trap 'rm -rf "$B"' EXIT
cd "$B" || exit 1
unset CONVEYOR_FOREMAN CONVEYOR_FOREMAN_DIR CONVEYOR_MAIN CONVEYOR_LANE
OLD=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
fail() { echo "FAIL [$CASE]: $*"; exit 1; }

t_oldclaim() {
  CASE=oldclaim T=$B/oldclaim
  local M=$T/main o=$T/data/conveyor/versions/$OLD
  ( export XDG_DATA_HOME=$T/data XDG_STATE_HOME=$T/state HOME=$T/home CONVEYOR_TEST_SHM=$T/shm CLAUDE_PROJECT_DIR=$M
    mkdir -p "$HOME" "$T/shm" "$o/conveyor/foreman" "$M/.conveyor" && git init -q "$M" \
      && jq -n --arg c "$OLD" '{plugin: {commit: $c}}' > "$M/.conveyor/project.json" \
      && printf '#!/usr/bin/env bash\necho "$*" >> %q\n' "$T/runs" > "$o/conveyor/foreman/waiter.sh" \
      && printf '#!/usr/bin/env bash\n' > "$o/conveyor/foreman/foreman.sh" \
      && chmod +x "$o/conveyor/foreman/waiter.sh" "$o/conveyor/foreman/foreman.sh" \
      || fail "the fixture was not made"
    # s1 was checked by an engine with marks.sh before (its file in foreman-checked), then the pin moved back.
    mkdir -p "$T/state/conveyor/foreman-checked" && : > "$T/state/conveyor/foreman-checked/s1" || fail "the fixture was not made"
    # The claim, as commands/foreman.md runs it, on the pinned engine with no marks.sh: it must take that file away.
    bash "$ROOT/shim.sh" conveyor/foreman/foreman.sh claim s1 || fail "the claim through the shim failed"
    # The pin's engine now has marks.sh, and s1 still has no index file.
    : > "$o/conveyor/foreman/marks.sh"
    echo '{"session_id":"s1"}' | CONVEYOR_HOOK=1 bash "$ROOT/shim.sh" conveyor/foreman/waiter.sh --check
    [ "$(cat "$T/runs" 2>/dev/null)" = --check ] \
      || fail "the shim ended the first --check hook on an engine with marks.sh of a session claimed on an engine without it"
    # That run is the one waiter.sh needs to index the mark: the stand-in writes none and exits 0, so the shim keeps
    # s1's checked file and the next hook ends.
    rm -f "$T/runs"
    echo '{"session_id":"s1"}' | CONVEYOR_HOOK=1 bash "$ROOT/shim.sh" conveyor/foreman/waiter.sh --check
    [ ! -e "$T/runs" ] || fail "the shim ran waiter.sh --check again for a session with no index file after its first run"
  ) || exit 1
}

# The older engine also claims from the hooks `foreman.sh start` (a /clear in the marked session) and `foreman.sh
# words` (the role accepted in words), never through `foreman.sh claim`. Bug it catches: the shim kept no file of an
# older-engine claim for those, so after the pin moved to an engine with marks.sh the session's --check hooks ended in the shim.
t_hookclaim() {
  CASE=hookclaim T=$B/hookclaim
  local M=$T/main o=$T/data/conveyor/versions/$OLD in s
  ( export XDG_DATA_HOME=$T/data XDG_STATE_HOME=$T/state HOME=$T/home CONVEYOR_TEST_SHM=$T/shm CLAUDE_PROJECT_DIR=$M
    mkdir -p "$HOME" "$T/shm" "$o/conveyor/foreman" "$M/.conveyor" && git init -q "$M" \
      && jq -n --arg c "$OLD" '{plugin: {commit: $c}}' > "$M/.conveyor/project.json" \
      && printf '#!/usr/bin/env bash\necho "$*" >> %q\n' "$T/runs" > "$o/conveyor/foreman/waiter.sh" \
      && printf '#!/usr/bin/env bash\ncat > %q.$1\n' "$T/input" > "$o/conveyor/foreman/foreman.sh" \
      && chmod +x "$o/conveyor/foreman/waiter.sh" "$o/conveyor/foreman/foreman.sh" \
      || fail "the fixture was not made"
    for s in start words; do
      in="{\"session_id\":\"s-$s\",\"prompt\":\"$(printf 'x%.0s' {1..300})\"}"
      printf '%s' "$in" | CONVEYOR_HOOK=1 bash "$ROOT/shim.sh" conveyor/foreman/foreman.sh "$s" \
        || fail "the $s hook through the shim failed"
      [ "$(cat "$T/input.$s")" = "$in" ] || fail "the $s hook's engine command did not get its input whole: $(cat "$T/input.$s")"
    done
    : > "$o/conveyor/foreman/marks.sh"
    for s in start words; do
      rm -f "$T/runs"
      echo "{\"session_id\":\"s-$s\"}" | CONVEYOR_HOOK=1 bash "$ROOT/shim.sh" conveyor/foreman/waiter.sh --check
      [ "$(cat "$T/runs" 2>/dev/null)" = --check ] \
        || fail "the shim ended the first --check hook of session s-$s, which the older engine's $s hook ran in"
    done
  ) || exit 1
}

# The prompt hooks `foreman.sh words` and `waiter.sh --check` run at once. Bug it catches: when the pin moved to an
# engine with marks.sh while the older engine's words hook ran, the --check hook ran waiter.sh before that hook wrote
# its mark and the shim kept the session's checked file, so the next --check hook ended with no waiter.sh run. The
# older engine's foreman.sh stand-in holds at its mark (two FIFOs) while the real shim runs the --check hook.
# Round ended: the --check ends before the claim does, so the claim must take away its checked file. Round held: the
# waiter.sh stand-in holds (two more FIFOs) until the claim has ended, so the claim must take away its pending file;
# a claim that leaves pending files lets that check write the checked file after it.
t_claimrace() {
  CASE=claimrace T=$B/claimrace
  local M=$T/main o=$T/data/conveyor/versions/$OLD bg ck round
  ( export XDG_DATA_HOME=$T/data XDG_STATE_HOME=$T/state HOME=$T/home CONVEYOR_TEST_SHM=$T/shm CLAUDE_PROJECT_DIR=$M
    mkdir -p "$HOME" "$T/shm" "$o/conveyor/foreman" "$M/.conveyor" && git init -q "$M" \
      && mkfifo "$T/at" "$T/go" "$T/wat" "$T/wgo" \
      && jq -n --arg c "$OLD" '{plugin: {commit: $c}}' > "$M/.conveyor/project.json" \
      && printf '#!/usr/bin/env bash\necho "$*" >> %q\n[ ! -e %q ] || { echo at > %q; read -r -t 10 _ < %q; }\n' \
        "$T/runs" "$T/hold" "$T/wat" "$T/wgo" > "$o/conveyor/foreman/waiter.sh" \
      && printf '#!/usr/bin/env bash\ncat > /dev/null; echo at > %q; read -r -t 10 _ < %q\n' "$T/at" "$T/go" > "$o/conveyor/foreman/foreman.sh" \
      && chmod +x "$o/conveyor/foreman/waiter.sh" "$o/conveyor/foreman/foreman.sh" \
      || fail "the fixture was not made"
    for round in ended held; do
      rm -f "$o/conveyor/foreman/marks.sh"
      echo '{"session_id":"s1"}' | CONVEYOR_HOOK=1 bash "$ROOT/shim.sh" conveyor/foreman/foreman.sh words & bg=$!
      read -r -t 10 _ < "$T/at" || fail "round $round: the older engine's words hook did not start"
      : > "$o/conveyor/foreman/marks.sh"
      [ "$round" = ended ] || : > "$T/hold"
      echo '{"session_id":"s1"}' | CONVEYOR_HOOK=1 bash "$ROOT/shim.sh" conveyor/foreman/waiter.sh --check & ck=$!
      [ "$round" = ended ] || read -r -t 10 _ < "$T/wat" || fail "round $round: the first --check did not run waiter.sh"
      [ "$round" = held ] || wait "$ck" || fail "round $round: the first --check through the shim failed"
      echo go > "$T/go"; wait "$bg" || fail "round $round: the words hook through the shim failed"
      [ "$round" = ended ] || { echo go > "$T/wgo"; wait "$ck"; } || fail "round $round: the first --check through the shim failed"
      rm -f "$T/runs" "$T/hold"
      echo '{"session_id":"s1"}' | CONVEYOR_HOOK=1 bash "$ROOT/shim.sh" conveyor/foreman/waiter.sh --check
      [ "$(cat "$T/runs" 2>/dev/null)" = --check ] \
        || fail "round $round: the shim ended the --check hook after an older engine's words hook marked the session during an earlier check"
    done
  ) || exit 1
}

# A plugin hook that the project's pinned commit, installed, does not have (the plugin is newer than the pin). Bug it
# catches: the shim said "Conveyor's guards are off" for it, while every guard that commit has still ran.
t_newhook() {
  CASE=newhook T=$B/newhook
  local M=$T/main o=$T/data/conveyor/versions/$OLD out
  ( export XDG_DATA_HOME=$T/data XDG_STATE_HOME=$T/state HOME=$T/home CONVEYOR_TEST_SHM=$T/shm CLAUDE_PROJECT_DIR=$M TMPDIR=$T/tmp
    mkdir -p "$HOME" "$T/shm" "$T/tmp" "$o/conveyor" "$M/.conveyor" && git init -q "$M" \
      && jq -n --arg c "$OLD" '{plugin: {commit: $c}}' > "$M/.conveyor/project.json" \
      && printf '#!/usr/bin/env bash\n' > "$o/conveyor/conveyor.sh" || fail "the fixture was not made"
    out=$(echo '{"session_id":"s1"}' | CONVEYOR_HOOK=1 bash "$ROOT/shim.sh" conveyor/guards/machine-service-guard.sh) \
      || fail "the hook failed: $out"
    [ -z "$out" ] || fail "the hook printed for a hook the installed pin does not have: $out"
    # A moved hook must still run the guard that the old pin supplies.
    mkdir -p "$o/.claude/hooks" && printf '#!/usr/bin/env bash\necho pinned\n' > "$o/.claude/hooks/machine-service-guard.sh" \
      && chmod +x "$o/.claude/hooks/machine-service-guard.sh" || fail "could not install the old guard"
    out=$(CONVEYOR_HOOK=1 bash "$ROOT/shim.sh" conveyor/guards/machine-service-guard.sh) || fail "old guard failed"
    [ "$out" = pinned ] || fail "the plugin skipped the pinned guard: $out"
  ) || exit 1
}

# A following project whose taken commit is not installed runs logged() in the foreground. Bug it
# catches: a take killed by a hook timeout leaves conveyor-engine.log.out.* in .git forever because nothing sweeps
# stale output files before mktemp. Covers stale (>24h), recent (<24h), unrelated sibling, and normal log recording.
t_logoutsweep() {
  CASE=logoutsweep T=$B/logoutsweep
  local M=$T/main p=$T/plugin o=$T/data/conveyor/versions/$OLD log=$T/main/.git/conveyor-engine.log now stale recent left
  ( export XDG_DATA_HOME=$T/data XDG_STATE_HOME=$T/state HOME=$T/home CONVEYOR_TEST_SHM=$T/shm CLAUDE_PROJECT_DIR=$M TMPDIR=$T/tmp
    mkdir -p "$HOME" "$T/shm" "$T/tmp" "$p/conveyor/lib" "$M/.conveyor" && git init -q "$M" \
      && cp "$ROOT/shim.sh" "$p/shim.sh" && cp "$ROOT/conveyor/lib/nofsmonitor.sh" "$ROOT/conveyor/lib/pluginpin.sh" "$p/conveyor/lib/" \
      && printf '{"plugin":{"follow":"main"}}\n' > "$M/.conveyor/project.json" \
      && jq -n --arg c "$OLD" '{commit: $c}' > "$M/.git/conveyor-engine.json" \
      && printf '#!/usr/bin/env bash\n[ ! -e %q ] && echo swept > %q || echo present > %q\nmkdir -p %q\nprintf "#!/usr/bin/env bash\\n" > %q && chmod +x %q\necho "take-output-ok $*"\n' \
        "$log.out.stale1" "$T/during" "$T/during" "$o/conveyor" "$o/conveyor/probe.sh" "$o/conveyor/probe.sh" > "$p/conveyor/conveyor.sh" \
      && chmod +x "$p/conveyor/conveyor.sh" \
      || fail "the fixture was not made"
    now=${EPOCHSECONDS:-$(date +%s)}
    TZ=UTC printf -v stale '%(%Y%m%d%H%M.%S)T' "$((now - 90000))"
    TZ=UTC printf -v recent '%(%Y%m%d%H%M.%S)T' "$((now - 82800))"
    printf 'old\n' > "$log.out.stale1" && TZ=UTC touch -t "$stale" "$log.out.stale1" \
      && printf 'live\n' > "$log.out.recent" && TZ=UTC touch -t "$recent" "$log.out.recent" \
      && printf 'keep\n' > "$log.keep" && TZ=UTC touch -t "$stale" "$log.keep" \
      || fail "the output fixtures were not made"
    echo '{}' | CONVEYOR_HOOK=1 bash "$p/shim.sh" conveyor/probe.sh 2>/dev/null \
      || fail "the foreground take through the shim failed"
    [ ! -e "$log.out.stale1" ] || fail "stale output file conveyor-engine.log.out.stale1 was not removed"
    [ "$(cat "$T/during" 2>/dev/null)" = swept ] || fail "stale output file was not swept before the take ran"
    [ -f "$log.out.recent" ] || fail "recent output file conveyor-engine.log.out.recent was removed"
    [ -f "$log.keep" ] || fail "unrelated file conveyor-engine.log.keep was removed"
    left=$(find "$M/.git" -maxdepth 1 -type f -name 'conveyor-engine.log.out.*' ! -name 'conveyor-engine.log.out.recent')
    [ -z "$left" ] || fail "unexpected output file left behind: $left"
    jq -e '.exit == 0 and (.output | contains("take-output-ok take wait"))' "$log" > /dev/null 2>&1 \
      || fail "engine log did not record normal take exit and output: $(cat "$log" 2>/dev/null)"
  ) || exit 1
}

# Bug caught (#4979 F3 / E1): starting on an older installed engine without owner_rules_update(), upgrading to a
# newer engine that delivers rules B in an interrupted wake (digest still absent), and pinning the older engine again
# left the Foreman on rules B because the older pin's words hook could not restore rules A.
t_revertoldpin() {
  CASE=revertoldpin T=$B/revertoldpin
  local NEW=bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb
  local M=$T/main FD=$T/fd o=$T/data/conveyor/versions/$OLD n=$T/data/conveyor/versions/$NEW out digest_a digest_b
  ( export XDG_DATA_HOME=$T/data XDG_STATE_HOME=$T/state HOME=$T/home CONVEYOR_TEST_SHM=$T/shm CLAUDE_PROJECT_DIR=$M CONVEYOR_FOREMAN_DIR=$FD
    mkdir -p "$HOME" "$T/shm" "$FD/pending" "$M/.conveyor" "$o/conveyor/foreman" "$n/conveyor/foreman" && git init -q "$M" \
      && printf 's1\n' > "$FD/session" \
      && jq -n --arg c "$OLD" '{plugin: {commit: $c}}' > "$M/.conveyor/project.json" \
      && printf '# Owner rules A\nRule one.\n' > "$o/conveyor/foreman/owner-rules.md" \
      && printf '#!/usr/bin/env bash\ncat >/dev/null\nmode=$(cat %q 2>/dev/null || true)\ncase "$mode" in\n  title) echo '"'"'{"hookSpecificOutput":{"hookEventName":"UserPromptSubmit","sessionTitle":"proj - foreman"}}'"'"' ;;\n  claim) echo '"'"'{"hookSpecificOutput":{"hookEventName":"UserPromptSubmit","sessionTitle":"proj - foreman","additionalContext":"claimed"}}'"'"' ;;\nesac\n' "$T/mode" > "$o/conveyor/foreman/foreman.sh" \
      && chmod +x "$o/conveyor/foreman/foreman.sh" \
      && cp -a "$ROOT/conveyor/foreman/." "$n/conveyor/foreman/" \
      && ln -s "$ROOT/conveyor/lib" "$n/conveyor/lib" \
      && cp -a "$ROOT/conveyor/pylib" "$n/conveyor/pylib" \
      && ln -s "$ROOT/conveyor/conveyor.sh" "$n/conveyor/conveyor.sh" \
      && printf '# Owner rules B\nRule two.\n' > "$n/conveyor/foreman/owner-rules.md" \
      || fail "the fixture was not made"
    digest_a=$(PYTHONPATH="$n/conveyor" python3 -S -c 'import sys; from pylib.foreman import context; print(context.owner_rules_digest(context.owner_rules_read(path=sys.argv[1])[0]))' "$o/conveyor/foreman/owner-rules.md")
    digest_b=$(PYTHONPATH="$n/conveyor" python3 -S -c 'import sys; from pylib.foreman import context; print(context.owner_rules_digest(context.owner_rules_read(path=sys.argv[1])[0]))' "$n/conveyor/foreman/owner-rules.md")
    # Pure older-engine session (no digest, no delivery record): shim emits nothing and writes no digest.
    out=$(echo '{"session_id":"s1","prompt":"hi"}' | CONVEYOR_HOOK=1 bash "$ROOT/shim.sh" conveyor/foreman/foreman.sh words) \
      || fail "pure older words failed"
    [ -z "$out" ] && [ ! -e "$FD/owner-rules-digest" ] \
      || fail "pure older session unexpectedly emitted or saved digest: out=$out"
    # Pin newer engine, deliver B in an interrupted wake (digest stays absent), then pin older engine again.
    jq -n --arg c "$NEW" '{plugin: {commit: $c}}' > "$M/.conveyor/project.json"
    bash "$n/conveyor/foreman/foreman.sh" rules-update s1 --defer owner-rules.pending.r1 --stop k1 --wait > /dev/null \
      || fail "new rules-update failed"
    mv "$FD/owner-rules.pending.r1" "$FD/owner-rules.sent-s1.123"
    jq -n --arg c "$OLD" '{plugin: {commit: $c}}' > "$M/.conveyor/project.json"
    out=$(echo '{"session_id":"s1","prompt":"hi"}' | CONVEYOR_HOOK=1 bash "$ROOT/shim.sh" conveyor/foreman/foreman.sh words) \
      || fail "reverted older words failed"
    jq -e '.hookSpecificOutput.additionalContext | contains("# Owner rules A")' <<<"$out" >/dev/null 2>&1 \
      || fail "older pin words did not restore rules A: $out"
    [ ! -e "$FD/owner-rules.sent-s1.123" ] && [ "$(<"$FD/owner-rules-digest")" = "s1 $digest_a" ] \
      || fail "older pin words did not resolve sent record and save digest A"
    # Second prompt on the older pin must not repeat rules A.
    out=$(echo '{"session_id":"s1","prompt":"again"}' | CONVEYOR_HOOK=1 bash "$ROOT/shim.sh" conveyor/foreman/foreman.sh words) \
      || fail "second older words failed"
    [ -z "$out" ] || fail "second older prompt repeated rules A: $out"
    # Committed digest B + older pin returning sessionTitle only: merges additionalContext cleanly.
    printf 's1 %s\n' "$digest_b" > "$FD/owner-rules-digest"
    echo title > "$T/mode"
    out=$(echo '{"session_id":"s1","prompt":"hi"}' | CONVEYOR_HOOK=1 bash "$ROOT/shim.sh" conveyor/foreman/foreman.sh words) \
      || fail "title merge older words failed"
    jq -e '.hookSpecificOutput.sessionTitle == "proj - foreman" and (.hookSpecificOutput.additionalContext | contains("# Owner rules A"))' <<<"$out" >/dev/null 2>&1 \
      || fail "older pin words did not merge additionalContext with sessionTitle: $out"
    # Older pin returning claim additionalContext: leaves it untouched and does not double-send.
    printf 's1 %s\n' "$digest_b" > "$FD/owner-rules-digest"
    echo claim > "$T/mode"
    out=$(echo '{"session_id":"s1","prompt":"be foreman"}' | CONVEYOR_HOOK=1 bash "$ROOT/shim.sh" conveyor/foreman/foreman.sh words) \
      || fail "claim older words failed"
    jq -e '.hookSpecificOutput.additionalContext == "claimed"' <<<"$out" >/dev/null 2>&1 \
      || fail "older pin claim additionalContext was overwritten: $out"
  ) || exit 1
}

cases=(oldclaim hookclaim claimrace newhook logoutsweep revertoldpin)
# The cases CONVEYOR_SHELL_TEST_CASE names (comma-separated), as the runner selects them; all of them with none set.
SEL=${CONVEYOR_SHELL_TEST_CASE:-${cases[*]}}; SEL=${SEL//,/ }
for c in $SEL; do case " ${cases[*]} " in *" $c "*) ;; *) echo "unknown case $c" >&2; exit 2 ;; esac; done
for c in $SEL; do t_"$c" || exit 1; echo "ok $c"; done
echo "ok [shim-oldclaim]"
