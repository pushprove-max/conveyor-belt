#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# This pack's lint-traps command (.conveyor/project.json, lint; .conveyor/lint-traps.sh) run by the engine's own gate
# (lintrun, conveyor/lib/lint.sh) on a card's change in a fixture repository that holds this checkout's script. Bug it
# catches: the pack had no command that runs lint-traps.sh, so a card that adds `$BASHPID` inside `$(...)` to a bash
# file landed with no finding.
set -u
ROOT=$(cd "$(dirname "$0")/.." && pwd -P)
T=$(mktemp -d); trap 'git -C "$T/main" worktree prune 2>/dev/null; rm -rf "$T"' EXIT
n=0; bad=0
ok() { n=$((n + 1)); echo "ok $n - $1"; }
no() { n=$((n + 1)); bad=1; echo "not ok $n - $1"; }
R=$T/main W=$T/cards/c7
g() { git -C "$R" "$@"; }

# Main: the test pack with this pack's lint-traps command, the script and a bash file with no trap.
mkdir -p "$R/.conveyor" "$T/cards" && g init -q -b main && g config user.email t@example.com && g config user.name t || exit 1
jq --slurpfile p "$ROOT/.conveyor/project.json" '.lint = ($p[0].lint | .commands |= map(select(.run // "" | test("lint-traps"))))' \
  "$ROOT/conveyor/lib/test-pack.json" > "$R/.conveyor/project.json" || exit 1
[ "$(jq '.lint.commands | length' "$R/.conveyor/project.json")" = 1 ] || { echo "not ok - the pack has no one lint-traps command"; exit 1; }
cp "$ROOT/.conveyor/lint-traps.sh" "$R/.conveyor/" && printf '#!/usr/bin/env bash\necho hi\n' > "$R/a.sh" || exit 1
g add -A && g commit -qm base && g worktree add -q --detach "$W" || exit 1
base=$(g rev-parse HEAD)

# The card's change: a T3 line at the end of a.sh.
echo 'me=$(echo "$BASHPID")' >> "$W/a.sh" && git -C "$W" add -A || exit 1
# The gate's run on the change, in a shell of the engine as conveyor.sh lint loads it, main being $R.
# shellcheck disable=SC2016 # expanded by the engine's shell
( export CONVEYOR_MAIN=$R CONVEYOR_CARDS=$T/cards
  . "$ROOT/conveyor/conveyor.sh" state-dir > /dev/null && . "$ROOT/conveyor/lib/slots.sh" && . "$ROOT/conveyor/lib/prompts.sh" \
    && . "$ROOT/conveyor/lib/push.sh" && . "$ROOT/conveyor/lib/lint.sh" || exit 9
  lintrun "$W" "$base" c7 "$T/run"; echo "exit $?"; cat "$T/run" ) > "$T/out" 2>&1
rep=$(sed 1d "$T/out" | jq -r '.reported[] | "\(.file):\(.line) \(.code)"' 2>/dev/null | paste -sd' ' -)
[ "$rep" = "a.sh:3 bashpid-subshell:" ] && head -1 "$T/out" | grep -qx 'exit 1' \
  && ok "a card's \$BASHPID inside \$(...) is a lint finding of the pack" || no "the gate on a BASHPID line: $(cat "$T/out")"

# Bug it catches: the linter refused this checkout's own lines that need the PID of the subshell while it runs
# (slot_cpuset's taskset calls, a test's ps or kill of its own subshell), so a card that only touched one of them
# failed lint. Each such line carries its `# lint-traps:` why; a new one in these files fails here too.
f="conveyor/lib/slots.sh conveyor/tests/lib.sh conveyor/tests/casetimeout.test.sh conveyor/tests/machineend.test.sh conveyor/tests/reserve.test.sh"
# shellcheck disable=SC2086 # f is a list of paths with no spaces
out=$(cd "$ROOT" && bash .conveyor/lint-traps.sh $f 2>&1); rc=$?
[ "$rc" = 0 ] && [ -z "$out" ] && ok "the lines that need a running subshell's PID are no lint finding" \
  || no "lint-traps.sh on $f (exit $rc): $out"

echo "1..$n"; exit $bad
