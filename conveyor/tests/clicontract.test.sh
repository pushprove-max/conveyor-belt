#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: the contract between the engine and each CLI's shared stub (tests/stubs/): the engine's own reading code
# (askmodel(), a build session's session1(), openissues()) run against the stub gets the answer the case set. A change to how the engine calls or reads a CLI, or to
# what the stub answers, fails here, in the card that makes it, not in the many files whose stubs fell out of step.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
# The engine folder, as lib.sh sets it: named here too, so the release closure (tools/closure.sh) follows this file's paths.
SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)
. "$SRC/tests/helpers/opencode.sh"

# A fresh report of the CLIs (occlis()) that gives the models of the case's builder and reviewer seats: names() then asks no CLI
# for its models, whose stub would print to the session's output and record a call of its own, and a judge can still be
# picked (with no model in the report there is none). Bug: main was red once names() asked each CLI (#4037).
seedclis() {
  occlis null
  jq -e --slurpfile c "$ST/control.json" 'reduce ($c[0] | .model, .reviewer) as $seat (.; .clis[$seat.cli] += [$seat.model])' \
    "$ST/clis.json" > "$ST/clis.new" && mv "$ST/clis.new" "$ST/clis.json" || fail "could not add the seats' models to the CLIs' report"
}

# askmodel() called alone in the engine shell, as `conveyor.sh run` makes it; prints its answer, else why not.
ctask() { # <the model's seat setup, a command>
  setup "[$(issue 7 2026-01-01)]"; export CODEX_HOME=$T/$CASE/codex-home; mkdir -p "$CODEX_HOME"; mkdir -p "$T/$CASE/cards"
  eval "$1"; seedclis
  ( export CONVEYOR_MAIN=$R CONVEYOR_CARDS=$T/$CASE/cards; . "$SRC/conveyor.sh" state-dir > /dev/null \
    && eval "$(grep '^\. "\$HERE/lib/' "$SRC/commands/run.sh")" && names \
    && d=$(mktemp -d) && askmodel "$d" 60 low "" question && cat "$d/answer" ) > "$T/$CASE/out" 2>&1
}

# A command run in the engine shell, as `conveyor.sh run` makes it; prints what it prints.
cread() { # <command>
  setup "[$(issue 7 2026-01-01)]"; mkdir -p "$T/$CASE/cards"; seedclis
  ( export CONVEYOR_MAIN=$R CONVEYOR_CARDS=$T/$CASE/cards; . "$SRC/conveyor.sh" state-dir > /dev/null \
    && eval "$(grep '^\. "\$HERE/lib/' "$SRC/commands/run.sh")" && names && eval "$1" ) > "$T/$CASE/out" 2>&1
}

# Bug: askmodel() reads a Claude seat's answer from the JSON `result`; a claude stub that answers plain text to
# --output-format json (as the stubs did before #800) left every same-file check failing far from the change.
t_contractclaude() {
  ctask 'echo "{\"ok\":1}" > "$STUB/claude-answer"' || fail "askmodel failed: $(cat "$T/$CASE/out")"
  [ "$(cat "$T/$CASE/out")" = '{"ok":1}' ] || fail "askmodel did not give the claude stub's answer: $(cat "$T/$CASE/out")"
}
# Bug: askmodel() given a JSON schema does not pass it to a claude that takes --json-schema, or reads the result's text
# and not its structured_output; or passes it to a claude that does not take the flag (it would refuse the call), or to
# any claude when no schema is given (a caller that reads text gets JSON).
t_contractclaudeschema() {
  # stub: answers as Claude Code does: structured_output only when --json-schema is given; its arguments kept
  cread 'printf "%s\n" "#!/usr/bin/env bash" "echo \"\$*\" >> \"\$STUB/asked\"; cat > /dev/null" \
      "jq -cn --arg a \"\$*\" '"'"'{type: \"result\", is_error: false, result: \"text\"} + (if \$a | test(\"--json-schema \") then {structured_output: {ok: 1}} else {} end)'"'"'" > "$STUB/claude" \
    && for x in 1:"{\"type\":\"object\"}" 0:"{\"type\":\"object\"}" 1:; do d=$T/$CASE/ask${x%%:*}${#x} && mkdir -p "$d" && CONVEYOR_CLAUDESCHEMA=${x%%:*} askmodel "$d" 60 low "" question "${x#*:}" && echo "${x%%:*} $(cat "$d/answer")"; done'
  [ "$(cat "$T/$CASE/out")" = $'1 {"ok":1}\n0 text\n1 text' ] \
    || fail "askmodel with a schema (claude takes --json-schema: 1, not: 0), then with none, did not give structured_output, then text, then text: $(cat "$T/$CASE/out")"
  [ "$(grep -c -- '--json-schema {"type":"object"}' "$STUB/asked")" = 1 ] && grep -q -- '--json-schema' <<<"$(head -n 1 "$STUB/asked")" \
    || fail "askmodel passed --json-schema other than once, on the call with a schema to a claude that takes it: $(cat "$STUB/asked")"
}
# Bug: claudedyn() does not read --json-schema from claude --help, so a claude that takes it never gets a schema; or,
# with CONVEYOR_CLAUDEDYN known and CONVEYOR_CLAUDESCHEMA not (a shell started before the second was kept), it reads no
# help, and the second stays unknown; or it reads the help again once both are known. A near name (--json-schemas) is no flag.
t_contractclaudeschemahelp() {
  # stub: --help prints $STUB/help and counts the call, as claudedyn() reads it
  cread 'printf "%s\n" "#!/usr/bin/env bash" "echo help >> \"\$STUB/helps\"; cat \"\$STUB/help\"" > "$STUB/claude"
    echo "  --append-system-prompt <text> --json-schema <schema>   JSON Schema for structured output" > "$STUB/help"
    unset CONVEYOR_CLAUDEDYN CONVEYOR_CLAUDESCHEMA; claudedyn; echo "$CONVEYOR_CLAUDEDYN$CONVEYOR_CLAUDESCHEMA$CONVEYOR_CLAUDEAPPEND"
    echo "  --append-system-prompt-file --json-schemas <x>" > "$STUB/help"; CONVEYOR_CLAUDEDYN=1; unset CONVEYOR_CLAUDESCHEMA; claudedyn; echo "$CONVEYOR_CLAUDEDYN$CONVEYOR_CLAUDESCHEMA$CONVEYOR_CLAUDEAPPEND"
    claudedyn; echo "$CONVEYOR_CLAUDEDYN$CONVEYOR_CLAUDESCHEMA$CONVEYOR_CLAUDEAPPEND"'
  [ "$(cat "$T/$CASE/out")" = $'011\n000\n000' ] && [ "$(wc -l < "$STUB/helps")" = 2 ] \
    || fail "schema and append flags or their near names gave the wrong capabilities or repeated the probe: $(cat "$T/$CASE/out") reads: $(cat "$STUB/helps" 2>&1)"
}
# Bug: askmodel() reads a Codex seat's answer from the file its -o flag names; a codex stub that writes it elsewhere fails
# every call on a Codex seat.
t_contractcodex() {
  ctask 'echo "{\"ok\":1}" > "$STUB/codex-answer"; seatset model cx-1 codex' \
    || fail "askmodel failed: $(cat "$T/$CASE/out")"
  [ "$(cat "$T/$CASE/out")" = '{"ok":1}' ] || fail "askmodel did not give the codex stub's answer: $(cat "$T/$CASE/out")"
}
# Bug: askmodel() reads an OpenCode seat's answer from the text of the last step of `opencode run --format json`; a stub
# that cannot answer a run (the shared one exited 1) leaves every OpenCode seat case failing. Bugs too: on OpenCode 2.x
# (the stand-in's default) a read-only run (ocrun()) is given arguments 2.x does not have, so every OpenCode review,
# judge call and ask fails; or it runs without --standalone and joins the shared `opencode service`, whose config
# holds none of the read-only permissions the run gives it.
t_contractopencode() {
  ctask 'echo "{\"ok\":1}" > "$STUB/opencode-answer"; seatset model opencode:p/m' \
    || fail "askmodel failed: $(cat "$T/$CASE/out")"
  [ "$(cat "$T/$CASE/out")" = '{"ok":1}' ] || fail "askmodel did not give the opencode stub's answer: $(cat "$T/$CASE/out")"
  [ "$(cat "$STUB/sessions")" = 'run --standalone --archived --format json --agent conveyor-readonly -m p/m#low' ] \
    || fail "an OpenCode read-only run on the stand-in's default 2.x did not run standalone with the effort as the model's variant: $(cat "$STUB/sessions")"
}
# Issue 3067: Conveyor runs OpenCode 2.x alone. Bugs: an OpenCode review (opencodereview()) or judge call (judgecall(),
# judgeoc()) on the stand-in's default 2.x starts without --standalone --archived, so it joins the shared service
# without its read-only permissions, or with the effort given otherwise than as the model's variant. Each is called
# alone, as review() and the review step call them, on a worktree with a staged change for the judge to read.
t_contractocreviewjudge() {
  cread 'echo "VERDICT: GO" > "$STUB/opencode-answer"; w=$CONVEYOR_CARDS/c7 && git -C "$R" worktree add -q --detach "$w" \
    && echo built > "$w/built.txt" && git -C "$w" add built.txt && export REVIEW_TIMEOUT=60 \
    && { opencodereview "$w" brief instructions opencode:p/m high; CALLSEAT="{\"agent\":\"opencode\",\"model\":\"opencode:p/m\",\"effort\":\"low\"}" judgecall "$w" instructions findings; } > /dev/null 2>&1; cat "$STUB/sessions"'
  [ "$(cat "$T/$CASE/out")" = "$(printf '%s\n' 'run --standalone --archived --format json --agent conveyor-readonly -m p/m#high' 'run --standalone --archived --format json --agent conveyor-readonly -m p/m#low')" ] \
    || fail "the OpenCode review (effort high), then the judge call (effort low), did not each start once with --standalone --archived and the effort as the model's variant: $(cat "$T/$CASE/out")"
}
# Bug: an OpenCode 2.x with no --standalone runs a read-only run (ocrun()) in the shared service, without its permissions.
t_contractopencodenostandalone() {
  ctask 'echo "{\"ok\":1}" > "$STUB/opencode-answer"; echo 2.3.0 > "$STUB/opencode-version"; echo "  --archived" > "$STUB/opencode-help"; seatset model opencode:p/m' \
    && fail "askmodel answered on an OpenCode 2.3.0 whose run --help lists no --standalone: $(cat "$T/$CASE/out")"
  [ ! -e "$STUB/sessions" ] || fail "an OpenCode 2.3.0 with no --standalone ran: $(cat "$STUB/sessions")"
}
# A build session run alone (session1(): the seat's ready check, builder()'s call of the CLI and the usage reader the
# seat's CLI takes) on a fresh worktree of the case's main; prints the step's usage, else why not; then runs <after>.
csession() { # <the builder seat's setup> [<after>: commands on the worktree $w]
  setup "[$(issue 7 2026-01-01)]"; export CODEX_HOME=$T/$CASE/codex-home; mkdir -p "$CODEX_HOME" "$T/$CASE/cards"
  eval "$1"; seedclis
  ( export CONVEYOR_MAIN=$R CONVEYOR_CARDS=$T/$CASE/cards; . "$SRC/conveyor.sh" state-dir > /dev/null \
    && eval "$(grep '^\. "\$HERE/lib/' "$SRC/commands/run.sh")" && names \
    && w=$CONVEYOR_CARDS/c7 && git -C "$R" worktree add -q --detach "$w" && echo '{}' > "$w.settings" \
    && session1 "$w" brief build | jq -c '.usage' && eval "${2:-}" ) > "$T/$CASE/out" 2>&1
}
# Bug: a Claude build session's usage is read from the stream builder() asks for (--output-format stream-json,
# SESSIONREAD); a builder that asks for another form, or a stub that answers in another, leaves a card's usage unread.
t_contractusageclaude() {
  csession : || fail "the session failed: $(cat "$T/$CASE/out")"
  [ "$(jq -c '{input, write, read, output}' "$T/$CASE/out" 2>&1)" = '{"input":10,"write":20,"read":999,"output":5}' ] \
    || fail "the session's usage is not the claude stub's: $(cat "$T/$CASE/out")"
}
# Bug: a Codex build session starts only past cxready() (`codex exec --help`) and its usage is read from the events
# `codex exec --json` prints (CODEXREAD); a stub or a builder out of step with either leaves a Codex card unbuilt or unread.
t_contractusagecodex() {
  csession 'seatset model cx-1 codex' \
    || fail "the session failed: $(cat "$T/$CASE/out")"
  [ "$(jq -c '{input, read, output}' "$T/$CASE/out" 2>&1)" = '{"input":40,"read":60,"output":7}' ] \
    || fail "the session's usage is not the codex stub's: $(cat "$T/$CASE/out")"
}
# Bug: a Codex review's usage is read from the events `codex exec --json` prints (REVIEWREAD), its verdict from the -o
# file; a codexreview() that drops --json gets the verdict but no usage, and the review fails as one that reported none.
t_contractusagecodexreview() {
  cread 'echo GO > "$STUB/review.1" && w=$CONVEYOR_CARDS/c7 && git -C "$R" worktree add -q --detach "$w" \
    && REVIEW_TIMEOUT=60 codexreview "$w" brief instructions cx-1 low | jq -c ".usage"' \
    || fail "the review failed: $(cat "$T/$CASE/out")"
  [ "$(jq -c '{input, read, output}' "$T/$CASE/out" 2>&1)" = '{"input":40,"read":60,"output":7}' ] \
    || fail "the review's usage is not the codex stub's: $(cat "$T/$CASE/out")"
}
# A Codex review run alone, as t_contractusagecodexreview runs one, with the stub's arguments kept in $STUB/codex-args.
# The worktree holds the build's change, built.txt, staged as a review is given it; the stub's review writes wrote.txt
# and stages new.txt, and new.pyc, a file git's exclude file ignores, by git add -f; the worktree's files and its
# staged files are printed after.
cxreview() { # [NAME=value: the review's environment]
  cread 'sed -i "2a printf \"%s\\\\n\" \"\$*\" >> \"\$STUB/codex-args\"" "$STUB/codex" && echo GO > "$STUB/review.1" && echo "echo x > wrote.txt; echo y > new.txt; git add new.txt; echo z > new.pyc; git add -f new.pyc" > "$STUB/review-cmd" && w=$CONVEYOR_CARDS/c7 && git -C "$R" worktree add -q --detach "$w" \
    && x=$(git -C "$w" rev-parse --path-format=absolute --git-common-dir)/info && mkdir -p "$x" && echo "*.pyc" >> "$x/exclude" \
    && echo built > "$w/built.txt" && git -C "$w" add built.txt && '"$*"' REVIEW_TIMEOUT=60 codexreview "$w" brief instructions cx-1 low > /dev/null && cat "$STUB/codex-args" && ls "$w" && git -C "$w" diff --cached --name-only | sed "s/^/staged: /"'
}
# Bug: in a benchmark's task container Codex's own sandbox cannot start a command, so a review run with -s read-only
# there read nothing and blocked the card; one run with none must not leave a write of its own in the worktree.
# Bug (R110): a new file the review staged was left in the index, as git restore and clean put back only the files,
# so the card's change took in a file its build never made; the put back must keep the build's staged built.txt, not
# go back to the last commit.
t_cxreviewbox() {
  cxreview CONVEYOR_BENCH_BOX=1 || fail "the review failed: $(cat "$T/$CASE/out")"
  grep -q -- '^exec --json --dangerously-bypass-approvals-and-sandbox ' "$T/$CASE/out" && ! grep -q -- ' -s ' "$T/$CASE/out" \
    || fail "the review in a benchmark's container kept Codex's sandbox: $(cat "$T/$CASE/out")"
  ! grep -q '^wrote.txt$' "$T/$CASE/out" || fail "the unsandboxed review's write was left in the worktree: $(cat "$T/$CASE/out")"
  ! grep -q 'new.txt$' "$T/$CASE/out" || fail "the file the unsandboxed review staged was left in the index or the worktree: $(cat "$T/$CASE/out")"
  # Bug: an ignored file the review staged by git add -f left the index but stayed in the worktree, as git clean
  # skips an ignored file.
  ! grep -q 'new.pyc$' "$T/$CASE/out" || fail "the ignored file the unsandboxed review staged with git add -f was left in the index or the worktree: $(cat "$T/$CASE/out")"
  grep -qx 'built.txt' "$T/$CASE/out" && grep -qx 'staged: built.txt' "$T/$CASE/out" \
    || fail "the build's staged built.txt was lost when the worktree was put back after the unsandboxed review: $(cat "$T/$CASE/out")"
}
# Bug: a Codex build in a benchmark's task container (the arm whose builder is Codex) ran in Codex's own sandbox
# (-s workspace-write), which cannot start a command there, so it could change no file.
t_cxbuildbox() {
  csession 'seatset model cx-1 codex; export CONVEYOR_BENCH_BOX=1
    sed -i "2a printf \"%s\\\\n\" \"\$*\" >> \"\$STUB/codex-args\"" "$STUB/codex"' || fail "the session failed: $(cat "$T/$CASE/out")"
  grep -q -- '^exec --json --dangerously-bypass-approvals-and-sandbox -C ' "$STUB/codex-args" && ! grep -q -- ' -s ' "$STUB/codex-args" \
    || fail "the build in a benchmark's container kept Codex's sandbox: $(cat "$STUB/codex-args" 2>&1)"
}
# Bug: a Codex judge in a benchmark's task container kept Codex's own sandbox, or left a write of its own in the worktree;
# a new file it staged was left in the index (R110, as the review's in t_cxreviewbox), or the build's staged built.txt
# was lost when it was put back.
t_cxjudgebox() {
  cread 'sed -i "2a printf \"%s\\\\n\" \"\$*\" >> \"\$STUB/codex-args\"" "$STUB/codex" && echo "F1 DECLINE: no" > "$STUB/review.1" \
    && echo "echo x > wrote.txt; echo y > new.txt; git add new.txt" > "$STUB/review-cmd" && w=$CONVEYOR_CARDS/c7 && git -C "$R" worktree add -q --detach "$w" \
    && echo built > "$w/built.txt" && git -C "$w" add built.txt && CALLSEAT="{\"agent\":\"codex\",\"model\":\"x\",\"effort\":\"low\"}" CONVEYOR_BENCH_BOX=1 REVIEW_TIMEOUT=60 judgecall "$w" instructions findings > /dev/null \
    && cat "$STUB/codex-args" && ls "$w" && git -C "$w" diff --cached --name-only | sed "s/^/staged: /" && jq -c "{judgelive: {model, effort}}" <<<"$WATCHED"' || fail "the judge failed: $(cat "$T/$CASE/out")"
  grep -q -- '^exec --json --dangerously-bypass-approvals-and-sandbox ' "$T/$CASE/out" && ! grep -q -- ' -s ' "$T/$CASE/out" \
    || fail "the judge in a benchmark's container kept Codex's sandbox: $(cat "$T/$CASE/out")"
  # Issue 1085: the judge's live record names the effort it runs at, which the Board shows beside its model. The
  # watch removes the record as the judge ends; its last one is WATCHED (watch(), lib/session.sh).
  grep -qx '{"judgelive":{"model":"x","effort":"low"}}' "$T/$CASE/out" || fail "the judge's live record lost its effort: $(cat "$T/$CASE/out")"
  ! grep -q '^wrote.txt$' "$T/$CASE/out" || fail "the unsandboxed judge's write was left in the worktree: $(cat "$T/$CASE/out")"
  ! grep -q 'new.txt$' "$T/$CASE/out" || fail "the file the unsandboxed judge staged was left in the index or the worktree: $(cat "$T/$CASE/out")"
  grep -qx 'built.txt' "$T/$CASE/out" && grep -qx 'staged: built.txt' "$T/$CASE/out" \
    || fail "the build's staged built.txt was lost when the worktree was put back after the unsandboxed judge: $(cat "$T/$CASE/out")"
}
# Bug it catches: a Codex judge call whose events held no token usage (the fast resolver stalled before Codex counted
# them) gave {model, effort, sec} with no unread, so fitrec() (lib/claim.sh) recorded a fit line that spent() and the
# Board count as no call. Its line says why its usage is not read, and has no usage: a call that answered, and one
# that failed (the CLI exits 1, as a stalled resolver's call ends), whose line fitrec() records too.
t_cxjudgenousage() {
  # shellcheck disable=SC2016 # expanded in cread's shell
  # review.2 too: with none, the stub's second call exits on its read before it prints the events or reads codex-rc.
  cread 'echo "F1 DECLINE: no" | tee "$STUB/review.1" > "$STUB/review.2" && echo "{\"type\":\"thread.started\"}" > "$STUB/codex-usage" && w=$CONVEYOR_CARDS/c7 \
    && git -C "$R" worktree add -q --detach "$w" && export CALLSEAT="{\"agent\":\"codex\",\"model\":\"x\",\"effort\":\"low\"}" REVIEW_TIMEOUT=60 \
    && judgecall "$w" instructions findings > "$T/$CASE/ok" && echo 1 > "$STUB/codex-rc" && ! judgecall "$w" instructions findings > "$T/$CASE/failed"' \
    || fail "the judge did not answer once and then fail: $(cat "$T/$CASE/out" "$T/$CASE/ok" "$T/$CASE/failed" 2>&1)"
  jq -se 'last | (.unread | type) == "string" and (.usage | type) != "object" and .model == "x" and .failed == null' "$T/$CASE/ok" >/dev/null \
    || fail "a Codex judge call with no usage in its events gave no unread: $(cat "$T/$CASE/ok")"
  jq -se 'last | (.unread | type) == "string" and (.usage | type) != "object" and (.failed | type) == "string"' "$T/$CASE/failed" >/dev/null \
    || fail "a failed Codex judge call with no usage in its events gave no unread: $(cat "$T/$CASE/failed")"
}
# Bug (#3053): a judge call outside the review named no CLI on its line: fitrec() (lib/claim.sh) dropped the cli the
# fast resolver's judge call gives (judgecall()), and askuse() (lib/control.sh: the split, grown and seat-picker
# calls' lines) gave none, so the Card Inspector's model pill of those steps read null. Each names its seat's, codex.
t_judgecallcli() {
  # shellcheck disable=SC2016 # expanded in cread's shell
  cread 'echo "F1 DECLINE: no" > "$STUB/review.1" && w=$CONVEYOR_CARDS/c7 && git -C "$R" worktree add -q --detach "$w" \
    && export CALLSEAT="{\"agent\":\"codex\",\"model\":\"x\",\"effort\":\"low\"}" REVIEW_TIMEOUT=60 && j=$(judgecall "$w" instructions findings) \
    && record() { printf "%s\n" "$5"; } && fitrec c7 7 ok judge "" "$j" > "$T/$CASE/fit" && mkdir "$T/$CASE/ask" && askuse codex "$T/$CASE/ask" x low 3 > "$T/$CASE/ask.out"' \
    || fail "the judge call, the fit line or the call's usage failed: $(cat "$T/$CASE/out")"
  [ "$(jq -r '"\(.fitKind) \(.model) \(.cli)"' "$T/$CASE/fit")" = 'judge x codex' ] || fail "the fit line of a Codex judge call does not name codex: $(cat "$T/$CASE/fit")"
  [ "$(jq -r .cli "$T/$CASE/ask.out")" = codex ] || fail "a Codex call's usage does not name codex: $(cat "$T/$CASE/ask.out")"
}
# Bug: a review outside a benchmark's container ran without Codex's read-only sandbox.
t_cxreviewsandbox() {
  cxreview || fail "the review failed: $(cat "$T/$CASE/out")"
  grep -q -- '^exec --json -s read-only ' "$T/$CASE/out" && ! grep -q -- 'dangerously-bypass-approvals' "$T/$CASE/out" \
    || fail "the review lost Codex's read-only sandbox: $(cat "$T/$CASE/out")"
  # Bug (issue 3274): with no approval reviewer, Codex 0.176.0 and later sent each approval request to a person, whom
  # `codex exec` has not, and under approval_policy never it refused each `rm -f`, so a review ran no command.
  grep -q -- '^exec --json -s read-only -c approvals_reviewer="auto_review" ' "$T/$CASE/out" \
    && ! grep -q -- 'approval_policy' "$T/$CASE/out" \
    || fail "the review was not given the automatic approval reviewer alone: $(cat "$T/$CASE/out")"
}
# Bug (issue 3274): a Codex build got no approval reviewer, so Codex 0.176.0 and later sent each approval request to a
# person and `codex exec` refused it, and under approval_policy never Codex refused the `rm -f` that the Bash guard's
# wrapper puts in each command; the card blocked with no change.
t_cxbuildsandbox() {
  csession 'seatset model cx-1 codex
    sed -i "2a printf \"%s\\\\n\" \"\$*\" >> \"\$STUB/codex-args\"" "$STUB/codex"' || fail "the session failed: $(cat "$T/$CASE/out")"
  grep -q -- '^exec --json -s workspace-write -c approvals_reviewer="auto_review" -C ' "$STUB/codex-args" \
    && ! grep -q -- 'approval_policy' "$STUB/codex-args" \
    || fail "the build was not given its sandbox and the automatic approval reviewer alone: $(cat "$STUB/codex-args" 2>&1)"
}
# Bug: a Codex review that stopped before any work, whose words could not be kept (the kept folder is a file here, so
# no folder can be made in it), gave a reason that first told staff to fix what its words say, words they cannot read;
# the step they can take, making the folder writable so the next try keeps them, came last.
t_cxnostartunkept() {
  # shellcheck disable=SC2016 # expanded in cread's shell
  cread 'echo 1 > "$STUB/codex-rc" && : > "$ST/kept" && w=$CONVEYOR_CARDS/c7 && git -C "$R" worktree add -q --detach "$w" \
    && { REVIEW_TIMEOUT=60 codexreview "$w" brief instructions cx-1 low; echo "rc=$?"; }'
  grep -q '^the codex CLI stopped before any work (exit 1): its words could not be kept in kept/c7 in the state folder: make the state folder writable, so that the next try keeps them; then fix what its words say' "$T/$CASE/out" \
    && grep -qx 'rc=2' "$T/$CASE/out" || fail "the reason of a review whose words could not be kept did not give the step staff can take first: $(cat "$T/$CASE/out")"
}
# Bug: a Claude review whose usage was only part read (one of its two results holds no usage) and that ended with a
# verdict copied its events and err to the kept folder, as a review that failed or gave no verdict keeps them.
t_claudepartverdict() {
  # shellcheck disable=SC2016 # expanded in cread's shell
  cread 'printf "%s\n" "{\"type\":\"result\",\"is_error\":false,\"result\":\"x\",\"usage\":{\"input_tokens\":1,\"cache_creation_input_tokens\":0,\"cache_read_input_tokens\":0,\"output_tokens\":1}}" \
      "{\"type\":\"result\",\"is_error\":false,\"subtype\":\"success\",\"result\":\"VERDICT: GO\"}" > "$STUB/claude-usage" && : > "$STUB/build" \
    && w=$CONVEYOR_CARDS/c7 && git -C "$R" worktree add -q --detach "$w" && REVIEW_TIMEOUT=60 claudereview "$w" brief instructions m low | jq -c "{unread}" \
    && { find "$ST/kept" -type f 2>/dev/null || :; } | sed "s/^/kept: /"' || fail "the review failed: $(cat "$T/$CASE/out")"
  grep -q '^{"unread":"1 of 2 results' "$T/$CASE/out" || fail "the review's usage was not read as part of it: $(cat "$T/$CASE/out")"
  ! grep -q '^kept: ' "$T/$CASE/out" || fail "a review with a verdict and part of its usage read kept its events: $(cat "$T/$CASE/out")"
}
# Bugs: an OpenCode build session starts only past ocready() (`opencode --version` is 2.x) and its usage is read from
# the events `opencode run --format json` prints (OPENCODEREAD); out of step, an OpenCode card is unbuilt or unread.
# On OpenCode 2.x a build session (ocready(), builder()) is refused, as 1.x alone was let start; or it runs
# without --standalone, in the shared `opencode service`, whose config does not load the card's guard plugin, so the
# session runs unguarded; or it is not given its config file, or that file names the 1.x plugin file, which 2.x drops
# (it loads a configured plugin only as a folder): t_opencodeguardv2 (opencode.test.sh) loads the folder named here.
# The version line is the one OpenCode 2.x prints (`opencode v2.4.1`).
# The builder seat opencode:p/m with no effort, as `control model opencode p/m` sets it: the seed's medium would be its variant.
ocnoeffort() { seatset model opencode:p/m && jq -c '.model.effort = null' "$ST/control.json" > "$STUB/c.new" && mv "$STUB/c.new" "$ST/control.json"; }
t_contractusageopencodev2() {
  csession 'echo ok > "$STUB/opencode-answer"; echo opencode v2.4.1 > "$STUB/opencode-version"; ocnoeffort' \
    || fail "the session failed on OpenCode v2.4.1: $(cat "$T/$CASE/out")"
  w=$T/$CASE/cards/c7
  [ "$(jq -c '{input, write, read, output}' "$T/$CASE/out" 2>&1)" = '{"input":100,"write":50,"read":1000,"output":20}' ] \
    && [ "$(cat "$STUB/sessions")" = 'run --standalone --archived --model p/m --format json --auto' ] \
    || fail "the OpenCode v2.4.1 session did not run standalone, or its usage was not read: $(cat "$T/$CASE/out") $(cat "$STUB/sessions" 2>&1)"
  [ "$(cat "$STUB/opencode-config")" = "$w.opencode.json" ] && [ "$(jq -c .plugin "$w.opencode.json")" = "[\"file://$SRC/opencode/v2\"]" ] \
    || fail "the OpenCode v2.4.1 session was not given the config that loads the 2.x guard plugin folder: $(cat "$STUB/opencode-config") $(cat "$w.opencode.json" 2>&1)"
}
# Bug: an OpenCode fix resumes the build's session by the sessionID the events of `opencode run --format json` carry
# (OCSESSID, claudelast()), with `opencode run --session <id>` (builder()), and the card keeps that id for tidy()
# (<worktree>.ocids); a reader or a builder out of step with the stub leaves every OpenCode fix cold.
t_contractresumeopencode() {
  csession 'echo ok > "$STUB/opencode-answer"; ocnoeffort' \
    'session1 "$w" "the fix brief" fix fix > /dev/null && cat "$w.ocids"' || fail "the build or the fix failed: $(cat "$T/$CASE/out")"
  [ "$(sed -n 2p "$STUB/sessions")" = 'run --standalone --archived --session s1 --model p/m --format json --auto' ] && [ "$(tail -n 1 "$T/$CASE/out")" = s1 ] \
    || fail "the OpenCode fix did not resume the stub's session s1, or the card did not keep its id: $(cat "$STUB/sessions") / $(cat "$T/$CASE/out")"
}
# Bug: openissues() reads the open issues from `gh issue list --json`; a gh stub that answers in another form leaves
# the pick with no issues.
t_contractgh() {
  cread 'openissues number,title | jq -c "map(.number)"' || fail "openissues failed: $(cat "$T/$CASE/out")"
  [ "$(cat "$T/$CASE/out")" = '[7]' ] || fail "openissues did not read the gh stub's issues: $(cat "$T/$CASE/out")"
}
# The shared claude stub alone in a folder of its own ($T/$CASE), with the build $1; nothing else of a case is needed.
stubonly() { # <the build>
  mkdir -p "$T/$CASE" && cp "$SRC/tests/stubs/claude" "$T/$CASE/claude" && printf '%s\n' "$1" > "$T/$CASE/build" # stub: the shared stub itself, run alone
}
# Bug: the stub answered --output-format json and stream-json alike, so a session that asked for the wrong one was
# still read here, and failed only on a real Claude Code: json with --verbose (as a session asks) prints every event
# in one array, which the stream reader (SESSIONREAD) cannot read, and stream-json with no --verbose is refused.
t_contractformats() {
  local d=$T/$CASE j s
  stubonly : || fail "the fixture could not be made"
  j=$(cd "$d" && STUB=$d ./claude -p --output-format json --verbose <<<brief | jq -cRn --arg m m --arg e "" --argjson s 0 "$CPDEFS$(<"$SRC/jq/sessionread.jq")")
  [ "$(jq -r '.unread // "read"' <<<"$j")" = 'the session output holds no event' ] \
    || fail "claude -p --output-format json --verbose, read as a session's stream, was read: $j"
  (cd "$d" && STUB=$d ./claude -p --output-format stream-json <<<brief > "$d/s.out" 2>&1); s=$?
  [ "$s" = 1 ] && grep -q 'requires --verbose' "$d/s.out" \
    || fail "claude -p --output-format stream-json with no --verbose did not fail (exit $s): $(cat "$d/s.out")"
  [ "$(cd "$d" && STUB=$d ./claude -p --permission-mode default --output-format json <<<q | jq -r .result)" = OK ] \
    || fail "claude -p --permission-mode default --output-format json (a call with no tools) did not give one result object"
}
# Bug: with a claude-usage stream (as t_metrics sets one), the stub printed the stream raw for every --output-format,
# so a session that asked for json --verbose was still read by the stream reader (SESSIONREAD).
t_contractusage() {
  local d=$T/$CASE j
  stubonly : || fail "the fixture could not be made"
  printf '%s\n' '{"type":"system","subtype":"init"}' '{"type":"result","is_error":false,"usage":{"input_tokens":10,"output_tokens":5}}' > "$d/claude-usage"
  local out
  out=$(cd "$d" && STUB=$d ./claude -p --output-format json --verbose <<<brief)
  # The array must hold every fixture event: an empty or cut array would also be unread as a stream.
  [ "$(jq -c 'map([.type, .usage.output_tokens])' <<<"$out")" = '[["system",null],["result",5]]' ] \
    || fail "claude -p --output-format json --verbose with claude-usage did not give every event in one array: $out"
  j=$(jq -cRn --arg m m --arg e "" --argjson s 0 "$CPDEFS$(<"$SRC/jq/sessionread.jq")" <<<"$out")
  [ "$(jq -r '.unread // "read"' <<<"$j")" = 'the session output holds no event' ] \
    || fail "claude -p --output-format json --verbose with claude-usage, read as a session's stream, was read: $j"
  j=$(cd "$d" && STUB=$d ./claude -p --output-format json <<<brief | jq -c '[.type, .usage.output_tokens]')
  [ "$j" = '["result",5]' ] || fail "claude -p --output-format json with claude-usage did not give its result object alone: $j"
  j=$(cd "$d" && STUB=$d ./claude -p --output-format stream-json --verbose <<<brief | jq -cRn --arg m m --arg e "" --argjson s 0 "$CPDEFS$(<"$SRC/jq/sessionread.jq")")
  [ "$(jq -r '.unread // "read"' <<<"$j")" = read ] || fail "claude -p --output-format stream-json --verbose with claude-usage was not read: $j"
}
# Bug: each session wrote its prompt to the one $STUB/brief and its build read it from there, so a build run beside
# another session (two cards at once) could read the other card's prompt. Each build waits until both sessions have
# written theirs, so the later write has always happened before either reads: a poll of the other stub, as only two
# stubs run at once can show the shared file.
t_stubbrief() {
  local d=$T/$CASE i
  stubonly 'i=0; while [ "$(wc -l < "$STUB/sessions")" -lt 2 ] && [ $i -lt 400 ]; do i=$((i + 1)); sleep 0.05; done
cp "$STUB/brief" "$STUB/read.$ME"' || fail "the fixture could not be made"
  for i in 1 2; do (cd "$d" && STUB=$d ME=$i ./claude -p --output-format stream-json --verbose <<<"prompt $i" > /dev/null) & done; wait
  [ "$(cat "$d/read.1" 2>&1)" = 'prompt 1' ] && [ "$(cat "$d/read.2" 2>&1)" = 'prompt 2' ] \
    || fail "two sessions at once did not each read their own prompt: 1 read '$(cat "$d/read.1" 2>&1)', 2 read '$(cat "$d/read.2" 2>&1)'"
}
# Issue 3059. Bug: the judge's call (askmodel()), the seat check (startcheck()) and the proxy check (routecall()) each
# sent `--tools "" --setting-sources ""` with no --settings file, a request no build session sends, and one a proxy
# answered with an empty result; each must start as a session does (claudebare(), lib/control.sh): its shared
# arguments, a --settings file that is there at the call, permission mode default and every built-in tool disallowed.
t_contractnotools() {
  # stub: the shared claude, behind a wrapper that keeps each -p call's arguments, after its --settings file's text
  local w l c
  w=$(cat <<'STUBEOF'
#!/usr/bin/env bash
a=("$@"); s=no-settings
for i in "${!a[@]}"; do [ "${a[i]}" != --settings ] || { s=settings-missing; [ ! -f "${a[i+1]}" ] || s=settings-file:$(cat "${a[i+1]}"); }; done
[ "${1:-}" != -p ] || printf '%s %s\n' "$s" "$*" >> "$STUB/calls"
exec "$STUB/claude.real" "$@"
STUBEOF
)
  cread 'mv "$STUB/claude" "$STUB/claude.real" && printf "%s\n" "$w" > "$STUB/claude" && chmod +x "$STUB/claude"
    echo "list=$CLAUDENOTOOLS"
    ASKSEAT=judge askmodel "$(mktemp -d)" 60 low "" question > /dev/null; echo "ask=$?"
    startcheck "{\"seat\": \"builder\", \"cli\": \"claude\", \"model\": \"m\", \"account\": \"\"}"; echo "start=$?"
    routecall claude m > /dev/null 2>&1; echo "route=$?"'
  l=$(sed -n 's/^list=//p' "$T/$CASE/out")
  # Every built-in tool Claude Code 2.1.337 has but StructuredOutput: its init event's tools, and those its binary names
  # that it lists in other setups (EndConversation, ReadMcpResourceDirTool, WaitForMcpServers and the rest).
  local t
  for t in Agent Task Bash TaskOutput TaskStop KillShell Edit MultiEdit Write Read Glob Grep LS NotebookEdit NotebookRead \
    WebFetch WebSearch TodoWrite ExitPlanMode EnterPlanMode AskUserQuestion Skill SlashCommand ToolSearch LSP EnterWorktree \
    ExitWorktree TaskCreate TaskGet TaskList TaskUpdate ListMcpResourcesTool ReadMcpResourceTool ReadMcpResourceDirTool \
    WaitForMcpServers EndConversation DesignSync ReportFindings PowerShell Config ScheduleWakeup CronCreate CronDelete \
    CronList Monitor RemoteTrigger PushNotification SendMessage ListAgents Workflow; do
    [[ ,$l, == *,$t,* ]] || fail "CLAUDENOTOOLS does not disallow the built-in tool $t: $l"
  done
  [[ ,$l, != *,StructuredOutput,* ]] || fail "CLAUDENOTOOLS disallows StructuredOutput, a --json-schema call's answer: $l"
  grep -qx 'ask=0' "$T/$CASE/out" && grep -qx 'start=0' "$T/$CASE/out" && grep -qx 'route=0' "$T/$CASE/out" \
    || fail "the judge's call, the seat check or the proxy check failed: $(cat "$T/$CASE/out")"
  [ "$(grep -c . "$STUB/calls" 2>/dev/null)" = 3 ] || fail "not 3 calls (the judge's, the seat check's, the proxy check's): $(cat "$STUB/calls" 2>&1)"
  while IFS= read -r c; do
    [[ $c == "settings-file:{} "* && $c == *" --setting-sources  --strict-mcp-config --settings "* && $c == *" --permission-mode default --disallowedTools $l "* && $c != *" --tools "* ]] \
      || fail "a call with no tools did not start as a session does (shared arguments, a settings file, every tool disallowed, no --tools): $c"
  done < "$STUB/calls"
}
# Issue 3063. Bug: acctrun() set CLAUDE_CODE_DISABLE_AUTO_MEMORY=1 for the three calls with no tools too, and through a
# proxy such a call came back empty; each must run with it unset (acctrun ... bare), also when the engine's own
# environment sets it, while a build session keeps it at 1.
t_contractnoautomemory() {
  # stub: the shared claude records each call's auto-memory variable in $STUB/memory; the case adds the call's kind.
  # The build runs with the variable unset in the engine's environment, so its 1 can only come from acctrun().
  cread 'export CLAUDE_CODE_DISABLE_AUTO_MEMORY=1
    d=$T/$CASE/ask && mkdir -p "$d" && ASKSEAT=judge askmodel "$d" 60 low "" question > /dev/null; echo "ask=$?"; echo ask >> "$STUB/memory"
    startcheck "{\"seat\": \"builder\", \"cli\": \"claude\", \"model\": \"m\", \"account\": \"\"}"; echo "start=$?"; echo start >> "$STUB/memory"
    routecall claude m > /dev/null 2>&1; echo "route=$?"; echo route >> "$STUB/memory"
    unset CLAUDE_CODE_DISABLE_AUTO_MEMORY; w=$CONVEYOR_CARDS/c7 && git -C "$R" worktree add -q --detach "$w" && echo "{}" > "$w.settings" && session1 "$w" brief build > /dev/null; echo "session=$?"; echo session >> "$STUB/memory"'
  grep -qx 'ask=0' "$T/$CASE/out" && grep -qx 'start=0' "$T/$CASE/out" && grep -qx 'route=0' "$T/$CASE/out" && grep -qx 'session=0' "$T/$CASE/out" \
    || fail "a call failed: $(cat "$T/$CASE/out")"
  [ "$(paste -sd ' ' "$STUB/memory" 2>&1)" = 'memory:unset ask memory:unset start memory:unset route memory:1 session' ] \
    || fail "the judge's call, the seat check and the route check did not run with the auto-memory variable unset, or the build session lost it: $(paste -sd ' ' "$STUB/memory" 2>&1)"
}
# Issue 3059. Bug: the session start and the judge's call each built the arguments every claude -p shares by itself;
# both must take them from claudeargs() (lib/control.sh), which a mark added to it here shows.
t_contractclaudeargs() {
  cread 'eval "$(declare -f claudeargs | sed "1s/^claudeargs/claudereal/")" && claudeargs() { claudereal "$@"; CLAUDE_ARGS+=(--helper-mark); }
    ASKSEAT=judge askmodel "$(mktemp -d)" 60 low "" question > /dev/null; echo "ask=$?"
    w=$CONVEYOR_CARDS/c7 && git -C "$R" worktree add -q --detach "$w" && echo "{}" > "$w.settings" && session1 "$w" brief build > /dev/null; echo "session=$?"'
  grep -q -- '--helper-mark' "$STUB/ask-args" 2>/dev/null \
    || fail "the judge's call did not take its shared arguments from claudeargs(): $(cat "$T/$CASE/out" "$STUB/ask-args" 2>&1)"
  grep -q -- ' --setting-sources  --strict-mcp-config --settings [^ ]*c7.settings .*--helper-mark' "$STUB/sessions" 2>/dev/null \
    || fail "the session start did not take its shared arguments from claudeargs(): $(cat "$T/$CASE/out" "$STUB/sessions" 2>&1)"
}
# Issue 3059. Bug: a call with no tools could run a tool the model asks for. The stub's model calls Bash, which it
# runs as Claude Code would: not at all when the tool is disallowed or not in --tools, refused in a permission mode
# other than bypassPermissions (no terminal to ask), else run; its answer after that is empty.
t_contractnotoolcall() {
  # stub: a claude whose model calls Bash, then answers nothing
  local s
  s=$(cat <<'STUBEOF'
#!/usr/bin/env bash
[ "${1:-}" != --help ] || exit 0
cat > /dev/null; a=("$@"); d='' m=default t=''
for i in "${!a[@]}"; do case ${a[i]} in --disallowedTools) d=,${a[i+1]}, ;; --permission-mode) m=${a[i+1]} ;; --tools) t=,${a[i+1]}, ;; esac; done
if [[ $d == *,Bash,* ]] || { [[ " $* " == *" --tools "* ]] && [[ $t != *,Bash,* ]]; }; then echo unavailable >> "$STUB/tool"
elif [ "$m" != bypassPermissions ]; then echo refused >> "$STUB/tool"
else echo ran >> "$STUB/tool"; fi
echo '{"type":"result","is_error":false,"result":"","num_turns":2}'
STUBEOF
)
  cread 'printf "%s\n" "$s" > "$STUB/claude"; ASKSEAT=judge askmodel "$(mktemp -d)" 60 low "" question; echo "ask=$?"'
  [ "$(cat "$STUB/tool" 2>&1)" = unavailable ] || fail "the judge's call left Bash to the model: $(cat "$STUB/tool" 2>&1)"
  grep -q '^the judge sent back an empty answer (exit 0, 2 turns)' "$T/$CASE/out" && grep -qx 'ask=1' "$T/$CASE/out" \
    || fail "askmodel() did not report the failed call: $(cat "$T/$CASE/out")"
}
# Issue 3059: askmodel() still fails with "an empty answer" when the claude gives an empty result.
t_contractclaudeempty() {
  ctask ': > "$STUB/claude-answer"' && fail "askmodel passed on an empty result: $(cat "$T/$CASE/out")"
  grep -q '^the builder sent back an empty answer (exit 0, 1 turn)' "$T/$CASE/out" || fail "askmodel did not name the empty answer: $(cat "$T/$CASE/out")"
}
# Self-heals entry hcc4033e9caa7. Bug it catches: routecall()'s warning when claude reports token usage 0 in every
# stream answer still named the removed /units command instead of /pulse.
t_contractzerousage() {
  local s
  s=$(cat <<'STUBEOF'
#!/usr/bin/env bash
[ "${1:-}" != --help ] || exit 0
cat > /dev/null
echo '{"type":"assistant","message":{"usage":{"input_tokens":0,"output_tokens":0}}}'
echo '{"type":"result","is_error":false,"result":"OK"}'
STUBEOF
)
  # stub: a claude whose stream-json assistant message reports zero token usage so routecall() emits its warning
  cread 'printf "%s\n" "$s" > "$STUB/claude"; routecall claude m 2>&1; echo "route=$?"'
  grep -qx 'route=0' "$T/$CASE/out" && grep -qF "a card's cost on /pulse and the Board is shown only when its step ends" "$T/$CASE/out" \
    && ! grep -qF '/units' "$T/$CASE/out" \
    || fail "routecall zero-usage warning did not name /pulse or still named /units: $(cat "$T/$CASE/out")"
}
# Issue 3593. Bug it catches: agyexec() passed --effort even when the model id already encoded a different effort
# suffix (e.g. gemini-4-neon-xhigh with effort medium from relask()/askmodel()), causing agy to exit 1 with a conflict.
t_contractagyeffort() {
  local s want
  command -v node >/dev/null || fail "node is needed for agyready()"
  s=$(cat <<'STUBEOF'
#!/usr/bin/env bash
cat > /dev/null; a=("$@"); m='' e=''
for i in "${!a[@]}"; do case ${a[i]} in --model) m=${a[i+1]} ;; --effort) e=${a[i+1]} ;; esac; done
if [[ $m =~ .+-(minimal|low|medium|high|xhigh|max)$ ]] && [ -n "$e" ] && [ "${BASH_REMATCH[1]}" != "$e" ]; then
  echo "error: invalid model selection (--model \"$m\" --effort \"$e\"): --model $m conflicts with --effort=$e" >&2; exit 1
fi
printf '%s|%s\n' "$m" "${e:-none}" >> "$STUB/agy-seen"
echo '{"event":"result","result":{"status":"SUCCESS","response":"ok","num_turns":1}}'
STUBEOF
)
  # shellcheck disable=SC2016 # expanded in cread's shell
  # stub: agy is not installed where tests run; rejects conflicting --model suffix and --effort as real agy does
  cread 'printf "%s\n" "$s" > "$STUB/agy" && chmod +x "$STUB/agy"
    jq -cn "{clis: {antigravity: [\"gemini-4-neon-medium\"]}}" > "$ST/clis.json"
    jq -c ".model = {cli: \"antigravity\", model: \"gemini-4-neon-low\"}" "$ST/control.json" > "$STUB/c.new" && mv "$STUB/c.new" "$ST/control.json"
    d=$T/$CASE/ask && mkdir -p "$d" && out=$(askmodel "$d" 60 medium "" question); echo "ask=$? out=$out ans=$(cat "$d/answer" 2>/dev/null)"
    for pair in "gemini-4-neon-xhigh:medium" "gemini-4-neon-minimal:low" "gemini-4-neon-high:high" "gemini-4-neon:medium" "gemini-4-neon-xhigh:" "gemini-4-high-preview:medium"; do
      (agyexec 60 "${pair%%:*}" "${pair#*:}" <<<q > /dev/null); echo "${pair}=$?"
    done'
  want=$(printf '%s\n' 'gemini-4-neon-medium|medium' 'gemini-4-neon-xhigh|none' 'gemini-4-neon-minimal|none' 'gemini-4-neon-high|high' 'gemini-4-neon|medium' 'gemini-4-neon-xhigh|none' 'gemini-4-high-preview|medium')
  grep -qx 'ask=0 out= ans=ok' "$T/$CASE/out" && ! grep -q '=[^0]$' "$T/$CASE/out" \
    && [ "$(cat "$STUB/agy-seen" 2>&1)" = "$want" ] \
    || fail "askmodel()/agyexec() passed a conflicting --effort or dropped a valid one: $(cat "$T/$CASE/out") seen: $(cat "$STUB/agy-seen" 2>&1)"
}
# Issue 3593. Bug it catches: askmodel() discarded $d/err and .result.error in $d/events when an Antigravity call
# exited non-zero, leaving callers like relask() with only exit 1.
t_contractagyerr() {
  local s
  command -v node >/dev/null || fail "node is needed for agyready()"
  s=$(cat <<'STUBEOF'
#!/usr/bin/env bash
cat > /dev/null
case $(cat "$STUB/agy-mode") in
  err) echo "error: bad flag token=secret123456" >&2; exit 1 ;;
  event-obj) echo '{"event":"result","result":{"status":"ERROR","error":{"code":400,"message":"model quota exceeded"}}}'; exit 1 ;;
  both) echo '{"event":"result","result":{"status":"ERROR","error":"model not found"}}'; echo "fatal: request failed" >&2; exit 1 ;;
  silent) exit 1 ;;
esac
STUBEOF
)
  # shellcheck disable=SC2016 # expanded in cread's shell
  # stub: agy is not installed where tests run; emits each failure shape (stderr, result.error object, both, silent)
  cread 'printf "%s\n" "$s" > "$STUB/agy" && chmod +x "$STUB/agy"
    : # antigravity models come from catalogue
    jq -c ".model = {cli: \"antigravity\", model: \"gemini-4-neon\"}" "$ST/control.json" > "$STUB/c.new" && mv "$STUB/c.new" "$ST/control.json"
    for m in err event-obj both silent; do
      echo "$m" > "$STUB/agy-mode"; d=$T/$CASE/ask-$m && mkdir -p "$d"
      out=$(askmodel "$d" 60 medium "" question); echo "$m|$?|$out"
    done'
  grep -qxF 'err|1|the builder sent back an error (exit 1); its error output: error: bad flag token=[left out]' "$T/$CASE/out" \
    && grep -qxF 'event-obj|1|the builder sent back an error (exit 1): model quota exceeded' "$T/$CASE/out" \
    && grep -qxF 'both|1|the builder sent back an error (exit 1): model not found; its error output: fatal: request failed' "$T/$CASE/out" \
    && grep -qxF 'silent|1|' "$T/$CASE/out" \
    || fail "askmodel() did not surface Antigravity errors cleanly from \$d/err and \$d/events: $(cat "$T/$CASE/out")"
}
# Issue 3746. Bug it catches: claudedyn() fails to detect --restricted (or accepts --restricted-mode / keeps a stale
# 4-bit CONVEYOR_CLAUDEHEADLESS), a no-tool or read-only caller omits --restricted when advertised (or passes it when
# absent), or a builder / debug testaction call passes --restricted.
t_contractclauderestrict() {
  local s
  s=$(cat <<'STUBEOF'
#!/usr/bin/env bash
if [ "${1:-}" = --help ]; then echo help >> "$STUB/helps"; cat "$STUB/help"; exit 0; fi
if [ "${1:-}" = --version ]; then echo '2.1.329 (Claude Code)'; exit 0; fi
cat > /dev/null
has=no; case " $* " in *" --restricted "*) has=yes ;; esac
echo "${TAG:-?}:$has" >> "$STUB/seen"
case " $* " in
  *" --output-format stream-json "*) echo '{"type":"system","subtype":"init"}'; echo '{"type":"result","is_error":false,"subtype":"success","result":"OK","num_turns":1,"usage":{"input_tokens":1,"output_tokens":1}}' ;;
  *) echo '{"type":"result","is_error":false,"subtype":"success","result":"OK","num_turns":1,"usage":{"input_tokens":1,"output_tokens":1}}' ;;
esac
STUBEOF
)
  # shellcheck disable=SC2016 # expanded in cread's shell
  # stub: records whether --restricted is passed on each claude -p call and prints controlled --help flags
  cread 'printf "%s\n" "$s" > "$STUB/claude" && chmod +x "$STUB/claude"
    . "$SRC/lib/planexec.sh" && . "$SRC/lib/healscheck.sh"
    planacct() { echo ""; }; REVIEW_TIMEOUT=60 PLANLIMIT=60
    echo "  --restricted-mode   not the flag" > "$STUB/help"
    CONVEYOR_CLAUDEHEADLESS=0000; claudedyn; echo "near=$CONVEYOR_CLAUDEHEADLESS:${CLAUDE_RESTRICT[*]}"
    echo "  --restricted   strip command tools" > "$STUB/help"
    CONVEYOR_CLAUDEHEADLESS=0000; claudedyn; echo "on=$CONVEYOR_CLAUDEHEADLESS:${CLAUDE_RESTRICT[*]}"
    w=$CONVEYOR_CARDS/c7 && git -C "$R" worktree add -q --detach "$w" && mkdir -p "$w.rv" && echo "{}" > "$w.settings"
    d=$T/$CASE/d && mkdir -p "$d" && : > "$d/h.ask"
    for mode in on off; do
      if [ "$mode" = on ]; then CONVEYOR_CLAUDEHEADLESS=00001; else CONVEYOR_CLAUDEHEADLESS=00000; fi
      export CONVEYOR_CLAUDEHEADLESS; claudedyn
      TAG=$mode-ask askmodel "$d" 60 low "" q > /dev/null
      TAG=$mode-rev claudereview "$w" b i m low > /dev/null 2>&1
      ( TAG=$mode-plan planexec claude m low "$w" <<<q ) > /dev/null 2>&1
      ( TAG=$mode-heals healsrun "{\"agent\":\"claude\",\"model\":\"m\",\"effort\":\"low\"}" "$w" "$d/h" 60 )
      TAG=$mode-ta stopped="" tasess claude m low "" "$w" q "$d/ta.txt" "$d/ta.ev" "$d/ta.err" 60
    done
    CONVEYOR_CLAUDEHEADLESS=00001; export CONVEYOR_CLAUDEHEADLESS; claudedyn
    ( how=debug stopped="" tools=Read,Grep,Glob,Bash,Edit,Write pm=acceptEdits box=(--settings "{}"); TAG=on-debug tasess claude m low "" "$w" q "$d/td.txt" "$d/td.ev" "$d/td.err" 60 )
    ( buildersandbox() { KEEP=(); }; TAG=on-build session1 "$w" brief build ) > /dev/null 2>&1
    echo "helps=$(wc -l < "$STUB/helps")"'
  local want
  want=$(printf '%s\n' \
    on-ask:yes on-rev:yes on-plan:yes on-heals:yes on-ta:yes \
    off-ask:no off-rev:no off-plan:no off-heals:no off-ta:no \
    on-debug:no on-build:no)
  grep -qx 'near=00000:' "$T/$CASE/out" \
    && grep -qx 'on=00001:--restricted' "$T/$CASE/out" \
    && grep -qx 'helps=2' "$T/$CASE/out" \
    && [ "$(cat "$STUB/seen" 2>&1)" = "$want" ] \
    || fail "claudedyn()/callers mishandled --restricted: out=$(cat "$T/$CASE/out") seen=$(cat "$STUB/seen" 2>&1)"
}

# Bug caught: session1() launched a guarded Claude session when claude --version was unreadable or below 2.1.329.
t_contractclaudegate() {
  local s
  s=$(cat <<'STUBEOF'
#!/usr/bin/env bash
if [ "${1:-}" = --version ]; then cat "$STUB/ver"; exit 0; fi
echo "called:$*" >> "$STUB/calls"
exit 9
STUBEOF
)
  # shellcheck disable=SC2016 # expanded in cread's shell
  # stub: returns controlled --version text and records if session1() ever launches a Claude build call.
  cread 'printf "%s\n" "$s" > "$STUB/claude" && chmod +x "$STUB/claude"
    w=$CONVEYOR_CARDS/c7 && git -C "$R" worktree add -q --detach "$w" && echo "{}" > "$w.settings"
    buildersandbox() { KEEP=(); }
    for v in "not-a-version" "2.1.328 (Claude Code)"; do
      printf "%s\n" "$v" > "$STUB/ver"
      out=$(session1 "$w" brief build 2>&1); rc=$?
      printf "v=%s rc=%s out=%s\n" "$v" "$rc" "$out"
    done'
  grep -qF 'v=not-a-version rc=1 out=missing: Claude Code 2.1.329 or later for the card guards (found no version at ' "$T/$CASE/out" \
    && grep -qF 'v=2.1.328 (Claude Code) rc=1 out=missing: Claude Code 2.1.329 or later for the card guards (found 2.1.328 at ' "$T/$CASE/out" \
    && [ ! -e "$STUB/calls" ] \
    || fail "session1() did not refuse unreadable or <2.1.329 Claude before launch: out=$(cat "$T/$CASE/out") calls=$(cat "$STUB/calls" 2>/dev/null)"
}
