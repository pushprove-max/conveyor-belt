#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Pins the refusal of a direct restart or stop of the machine's Conveyor service: `systemctl restart` of
# conveyor-machine.service ends every project's card sessions mid-step, so a session is sent to
# `conveyor.sh machine-restart`, which waits until the cards are done. A look at the service still passes, and the
# guard is registered as a PreToolUse Bash hook both in the plugin's hooks/hooks.json (every project's Foreman
# sessions) and in conveyor/card-settings.json (card sessions, which load no plugin).
set -u
unset CONVEYOR_CARD CONVEYOR_LANE CONVEYOR_RESEARCH_REPORTS CONVEYOR_PROJECT_DIR CLAUDE_PROJECT_DIR
SRC=$(cd "$(dirname "$0")/../../.." && pwd)
HOOK=$SRC/conveyor/guards/machine-service-guard.sh
PIN=0123456789abcdef0123456789abcdef01234567
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
export CONVEYOR_HOOK_FIRE_LOG=/dev/null CLAUDE_PLUGIN_ROOT=$SRC XDG_DATA_HOME=$T/data TMPDIR=$T/tmp
mkdir -p "$T/tmp"
PASS=0 FAIL=0
. "$(dirname "${BASH_SOURCE[0]}")/lib/said.sh" # a FAIL line names the command the hook was given
check() { if [ "$2" = "$3" ]; then PASS=$((PASS+1)); echo "ok   $1"; else FAIL=$((FAIL+1)); echo "FAIL $1 (expected $2, got $3)$(said)"; fi }
# run <command>: the hook's stderr, then rc=<its exit status>.
run() { jq -cn --arg c "$1" '{tool_name:"Bash", tool_input:{command:$c}}' | bash "$HOOK" 2>&1; echo "rc=$?"; }
# names <text>: yes when the text names the command conveyor.sh machine-restart, with its dot as written.
names() { grep -qF 'conveyor.sh machine-restart' <<<"$1" && echo yes || echo no; }

# Bug: a note that named the restart was read as a command. Only the shell runs the same input.
restart='systemctl --user restart conveyor-machine.service'
# A launcher hid the quoted command from the guard.
for launcher in 'systemd-run --user bash -c' 'flock /tmp/l bash -c' 'sshpass -p x ssh devhost' 'su -lc' \
  'bash retry.sh ssh devhost' 'python3 retry.py ssh devhost' \
  "bash -c '\"\$@\"' _ ssh devhost" 'python3 -m retry ssh devhost' '. retry.sh ssh devhost'; do
  check "$launcher runs the restart" rc=2 "$(run "$launcher '$restart'" | tail -n 1)"
done
# With no command argument the login shell reads its commands from stdin.
for shell in 'sudo -i' 'sudo -s' 'sudo -iu deploy' 'sudo -su deploy' 'su -' 'flock /tmp/l bash'; do
  check "$shell runs the restart on stdin" rc=2 "$(run "$shell <<'END'
$restart
END" | tail -n 1)"
done
# Interpreter searches and output were mistaken for process calls.
check "perl searches for the restart" rc=0 "$(run "perl -ne 'print if /$restart/' README.md")"
check "python prints the restart" rc=0 "$(run "python3 -c 'print(\"$restart\")'")"
check "run in printed advice is data" rc=0 "$(run "python3 -c 'print(\"Do not run $restart\")'")"
check "printed Markdown backticks are data" rc=0 "$(run "python3 -c 'print(\"\`$restart\`\")'")"
check "Perl backticks execute the restart" rc=2 "$(run "perl -e '\`$restart\`'" | tail -n 1)"
check "python runs the restart" rc=2 "$(run "python3 -c 'import os; os.system(\"$restart\")'" | tail -n 1)"
# A label or search term was mistaken for the program reading the note.
for reader in 'gh issue create --title note --label ssh --body-file -' 'grep -c bash'; do
  check "$reader reads a note" rc=0 "$(run "$reader <<'END'
$restart
END")"
done
check "writing a restart to a file passes" rc=0 "$(run "cat >note <<'END'
$restart
END")"
check "a restart fed to bash is refused" rc=2 "$(run "bash <<'END'
$restart
END" | tail -n 1)"
# Bug: a restart sent to another machine over ssh was let through, and ended that machine's card sessions.
out=$(run "ssh devhost 'systemctl --user restart conveyor-machine.service'")
check "a restart over ssh is refused" rc=2 "$(tail -n 1 <<<"$out")"
check "the refusal of a restart over ssh names conveyor.sh machine-restart" yes "$(names "$out")"
# Bug: a stop here ended this machine's card sessions with no restart after it.
out=$(run "systemctl --user stop conveyor-machine.service")
check "a stop is refused" rc=2 "$(tail -n 1 <<<"$out")"
check "the refusal of a stop names conveyor.sh machine-restart" yes "$(names "$out")"
# Bug: the unit named with no .service suffix, as systemctl accepts it, got past a check for the full name.
check "a restart of the unit with no .service suffix is refused" rc=2 "$(run "sudo systemctl restart conveyor-machine" | tail -n 1)"
# Bug: a verb in shell quotes, which bash passes to systemctl as the bare word, got past a check for the verb between
# spaces.
check "a restart with the verb in quotes is refused" rc=2 "$(run "systemctl --user 'restart' conveyor-machine.service" | tail -n 1)"
check "a stop with the verb in quotes is refused" rc=2 "$(run 'systemctl --user "stop" conveyor-machine.service' | tail -n 1)"
# Bug: a verb in bash's `$'...'` or `$"..."` quotes, which bash passes as the bare word, was read as `$restart` and let
# through.
check "a restart with the verb in \$'...' quotes is refused" rc=2 "$(run "systemctl --user \$'restart' conveyor-machine.service" | tail -n 1)"
check "a stop with the verb in \$'...' quotes is refused" rc=2 "$(run "systemctl --user \$'stop' conveyor-machine.service" | tail -n 1)"
check "a restart with the verb in \$\"...\" quotes is refused" rc=2 "$(run 'systemctl --user $"restart" conveyor-machine.service' | tail -n 1)"
check "a restart with the verb as \$'...' escapes is refused" rc=2 "$(run "systemctl --user \$'\\x72estart' conveyor-machine.service" | tail -n 1)"
# Bug: an escaped quote in `$'...'` was read as its end, so the `;` after it hid the restart in a quote that never closed.
check "a restart after a \$'...' quote with an escaped quote is refused" rc=2 \
  "$(run "echo \$'\\';' ; systemctl --user restart conveyor-machine.service" | tail -n 1)"
# A look at the service stops no card, so the guard must not cost a session that check.
check "is-active passes" rc=0 "$(run "systemctl --user is-active conveyor-machine.service")"
# Bug: a search for the restart command, its text one quoted argument that no shell runs, was refused as a restart.
# Bug: a backtick or $( that bash passes as data (escaped in double quotes, or in single quotes) made the guard read
# the search text as a command and refuse the search. A live one still runs, so it is still refused.
check "a search for the restart command in escaped backticks passes" rc=0 \
  "$(run 'git grep -nF "\`systemctl --user '"'restart'"' conveyor-machine\`" -- conveyor/guards/machine-service-guard.sh' | tail -n 1)"
check "a search for the restart command in backticks in single quotes passes" rc=0 \
  "$(run "git grep -F '\`systemctl restart conveyor-machine\`'" | tail -n 1)"
check "a search for the restart command in \$( ) in single quotes passes" rc=0 \
  "$(run "git grep -F '\$(systemctl restart conveyor-machine)'" | tail -n 1)"
check "a restart in backticks is refused" rc=2 "$(run 'echo `systemctl --user restart conveyor-machine`' | tail -n 1)"
check "a restart in backticks in double quotes is refused" rc=2 \
  "$(run 'echo "`systemctl --user restart conveyor-machine`"' | tail -n 1)"
check "a restart in backticks after a single-quoted word is refused" rc=2 \
  "$(run "echo 'x' \`systemctl --user restart conveyor-machine\`" | tail -n 1)"
# Bug: a live $( ) in one word (a path or -C made by git rev-parse) made the guard read the search text of every other
# word as a command, and refuse the search.
check "a search in escaped backticks beside a live \$( ) in the path passes" rc=0 \
  "$(run 'git grep -nF "\`systemctl --user '"'restart'"' conveyor-machine\`" -- "$(git rev-parse --show-toplevel)/x.sh"' | tail -n 1)"
check "a search for \$( ) in single quotes beside a live \$( ) in -C passes" rc=0 \
  "$(run "git -C \"\$(git rev-parse --show-toplevel)\" grep -F '\$(systemctl restart conveyor-machine)'" | tail -n 1)"
check "a restart in live backticks beside a live \$( ) in another word is refused" rc=2 \
  "$(run 'echo "$(pwd)" "`systemctl --user restart conveyor-machine`"' | tail -n 1)"
# Bug: the masked text of a $'...' (each character a _) was cut at a > where the text itself is not (a word that ends
# in > keeps the redirect after it), so the word counts differed and every word was read as live beside the live
# $( ) in -C: the search text in $'...' was read as a command and the search refused.
check "a search in \$'...' that ends in > before a redirect, beside a live \$( ) in -C, passes" rc=0 \
  "$(run "git -C \"\$(git rev-parse --show-toplevel)\" grep -F \$'\$(systemctl restart conveyor-machine)>'>/dev/null" | tail -n 1)"
# Bug: the masked $'2' cut `$'2'>/dev/null` into two words where the real text has one, so live[i] was the word before
# word i: the guard checked the redirect's slot in place of the $( ) word after it, and let the restart through.
check "a restart in a live \$( ) after a \$'2'> redirect is refused" rc=2 \
  "$(run "echo \$'2'>/dev/null \"\$(systemctl --user restart conveyor-machine)\"" | tail -n 1)"
# Bug: bash runs a $( ) or backtick on a line of an unquoted here-document even with apostrophes round it, but the
# guard read them as quotes and let the restart through. A quoted end word (<<'EOF') makes the body plain text.
RQ="'\$(systemctl --user restart conveyor-machine)'"
check "a restart in \$( ) in apostrophes in an unquoted here-document is refused" rc=2 \
  "$(run "cat <<EOF"$'\n'"$RQ"$'\n'"EOF" | tail -n 1)"
check "a stop in backticks in apostrophes in a <<- here-document is refused" rc=2 \
  "$(run "cat <<-EOF"$'\n\t'"'\`systemctl --user stop conveyor-machine\`'"$'\n\t'"EOF" | tail -n 1)"
check "a restart after an odd apostrophe in an unquoted here-document is refused" rc=2 \
  "$(run "cat <<EOF"$'\n'"it's"$'\n'"\$(systemctl --user restart conveyor-machine)"$'\n'"EOF" | tail -n 1)"
check "a restart in the second, unquoted, of two here-documents is refused" rc=2 \
  "$(run "cat <<'A' <<B"$'\n'"x"$'\nA\n'"$RQ"$'\n'"B" | tail -n 1)"
# Bug: the body was followed by segments, which also end at ; and |: a body line `EOF; text` ended the body, and a
# second << after a | was read as a body line, so the restart on the next body line got through.
check "a restart after a body line that starts with the end word and a ; is refused" rc=2 \
  "$(run "cat <<EOF"$'\nEOF; text\n'"$RQ"$'\n'"EOF" | tail -n 1)"
check "a restart in the body of a here-document opened after a | is refused" rc=2 \
  "$(run "cat <<A | cat <<B"$'\nx\nA\n'"$RQ"$'\n'"B" | tail -n 1)"
check "a restart with a quoted verb in \$( ) and text after it in a here-document is refused" rc=2 \
  "$(run "cat <<EOF"$'\n'"'\$(systemctl --user 'restart' conveyor-machine)' tail words"$'\n'"EOF" | tail -n 1)"
check "a restart in \$( ) in a quoted here-document passes" rc=0 \
  "$(run "cat <<'EOF'"$'\n'"$RQ"$'\n'"EOF" | tail -n 1)"
# A quoted end word expands nothing, so the search beside it is still data.
check "a search in single quotes after a quoted here-document passes" rc=0 \
  "$(run "cat <<'EOF'"$'\n'"$RQ"$'\nEOF\n'"git grep -F '\$(systemctl restart conveyor-machine)'" | tail -n 1)"
# Bug: the guard tracked where a body starts and ends, and each such reader missed a case: a << in quotes taken as the
# first opener, a line that ends in \ and that bash joins to the end word, and a case pattern's ) taken as the end of
# the $( ). Each let the restart through.
check "a restart in a here-document after a quoted << is refused" rc=2 \
  "$(run "printf '%s\n' '<<IGNORED' | cat <<EOF"$'\n'"$RQ"$'\n'"EOF" | tail -n 1)"
check "a restart after a line that bash joins to the end word is refused" rc=2 \
  "$(run "cat <<EOF"$'\nx\\\nEOF\n'"$RQ"$'\n'"EOF" | tail -n 1)"
# Bug: the opener `<\` newline `<EOF` (as in conveyor/foreman/filing-cause.test.sh) has no `<<` as written, so the
# body was not read as a here-document and the apostrophes round the restart were taken as quotes.
check "a restart in a here-document with an opener split by a \\ line end is refused" rc=2 \
  "$(run "cat <\\"$'\n'"<EOF"$'\n'"$RQ"$'\n'"EOF" | tail -n 1)"
# Bug: joining every \ line end also joined a comment's `<\` to the next line's `<<EOF`, which made `<<<EOF` (a here-
# string, no opener), though bash keeps a comment's lines apart and opens the here-document.
check "a restart in a here-document after a comment that ends in <\\ is refused" rc=2 \
  "$(run "# <\\"$'\n'"<<EOF cat"$'\n'"$RQ"$'\n'"EOF" | tail -n 1)"
# Bug: with the opener after that comment split between its two < (`<\`, then `<EOF`), the text as written held no <<
# and the joined text made `<<<EOF`, though bash keeps the comment's line and joins the opener's two lines.
check "a restart in a here-document whose split opener follows a comment that ends in <\\ is refused" rc=2 \
  "$(run "# <\\"$'\n'"<\\"$'\n'"<EOF cat"$'\n'"$RQ"$'\n'"EOF" | tail -n 1)"
check "case after do must not close the substitution at the pattern" rc=2 \
  "$(run 'cat <<END
$(for i in 1; do case x in x) systemctl --user restart conveyor-machine;; esac; done)
END' | tail -n 1)"
# Indentation before case hid the pattern and its ) ended the substitution early.
for indent in '' ' ' $'\n  '; do
  check "a restart in a case inside \$( ) in a here-document is refused" rc=2 \
    "$(run "cat <<EOF"$'\n'"'\$(${indent}case x in x) systemctl --user restart conveyor-machine;; esac)'"$'\n'"EOF" | tail -n 1)"
done
check "a restart with the verb in \$'...' escapes inside \$( ) in a here-document is refused" rc=2 \
  "$(run "cat <<EOF"$'\n'"'\$(systemctl --user \$'\\x72estart' conveyor-machine)'"$'\n'"EOF" | tail -n 1)"
check "is-active inside \$( ) in a here-document passes" rc=0 \
  "$(run "cat <<EOF"$'\n'"'\$(systemctl --user is-active conveyor-machine)'"$'\n'"EOF" | tail -n 1)"
check "a search for the restart command passes" rc=0 \
  "$(run "git grep -nF 'systemctl --user restart conveyor-machine.service' -- conveyor/lib/machine.sh" | tail -n 1)"
# Bug: an input redirect against the unit (bash passes only the unit to systemctl) stayed in the word the guard read,
# so the restart got through.
check "a restart with an input redirect against the unit is refused" rc=2 \
  "$(run "systemctl --user restart conveyor-machine.service</dev/null" | tail -n 1)"
check "a stop with a here-string against the bare unit is refused" rc=2 \
  "$(run "systemctl --user stop conveyor-machine<<<x" | tail -n 1)"
check "a restart in \$( ) with an input redirect against the unit is refused" rc=2 \
  "$(run 'echo "$(systemctl --user restart conveyor-machine</dev/null)"' | tail -n 1)"
check "a restart of another service with an input redirect passes" rc=0 \
  "$(run "systemctl --user restart conveyor-machine-2.service</dev/null" | tail -n 1)"
check "a restart of another service passes" rc=0 "$(run "systemctl --user restart conveyor-machine-2.service")"
check "a restart after an is-active in one command is refused" rc=2 \
  "$(run "systemctl --user is-active conveyor-machine.service && systemctl --user restart conveyor-machine.service" | tail -n 1)"
# Bug: the quick check read the raw text, so a name bash builds from $'...' escapes, quotes or a line join never had
# its words read, and the restart got through.
check "a restart with the verb and unit in \$'...' escapes is refused" rc=2 \
  "$(run "systemctl --user \$'restart' \$'conveyor\\x2dmachine.service'" | tail -n 1)"
check "a restart with systemctl in \$'...' escapes is refused" rc=2 \
  "$(run "\$'sys\\x74emctl' --user restart conveyor-machine.service" | tail -n 1)"
check "a stop with both names cut by quotes is refused" rc=2 \
  "$(run "system'ctl' --user stop conveyor\"-\"machine" | tail -n 1)"
check "a stop with the unit cut by \$\"...\" is refused" rc=2 \
  "$(run "systemctl --user stop conveyor\$\"-machine\"" | tail -n 1)"
check "an is-active with the unit in \$'...' escapes passes" rc=0 \
  "$(run "systemctl --user is-active \$'conveyor\\x2dmachine.service'" | tail -n 1)"
check "a restart of another service in \$'...' escapes passes" rc=0 \
  "$(run "systemctl --user restart \$'conveyor\\x2dmachine-2.service'" | tail -n 1)"
# Bug: the quick check decoded only the $'...' of this shell, so one sent over ssh (\$'...', decoded by the remote
# shell) was read as conveyorx2dmachine, and a name cut by \ and a line end was read with its line end: both passed.
check "a restart over ssh with the unit in \$'...' escapes is refused" rc=2 \
  "$(run "ssh devhost \"systemctl --user restart \\\$'conveyor\\\\x2dmachine.service'\"" | tail -n 1)"
check "a restart over ssh with systemctl in \$'...' escapes is refused" rc=2 \
  "$(run "ssh devhost \"\\\$'sys\\\\x74emctl' --user restart conveyor-machine.service\"" | tail -n 1)"
check "a stop over ssh with the unit cut by \$\"...\" is refused" rc=2 \
  "$(run "ssh devhost \"systemctl --user stop conveyor\\\$\\\"-machine\\\"\"" | tail -n 1)"
check "a restart with the unit cut by \\ and a line end is refused" rc=2 \
  "$(run $'systemctl --user restart conveyor-\\\nmachine.service' | tail -n 1)"
check "a restart with systemctl cut by \\ and a line end is refused" rc=2 \
  "$(run $'sys\\\ntemctl --user restart conveyor-machine.service' | tail -n 1)"
check "a restart over ssh with systemctl cut by \\ and a line end is refused" rc=2 \
  "$(run $'ssh devhost "sys\\\\\ntemctl --user restart conveyor-machine.service"' | tail -n 1)"
# Bug: ssh and eval join their words with spaces and a shell decodes that text again, but only a word with a space in
# it was read again, so a $'...' unit given as a word of its own got through.
check "a restart over ssh with the \$'...' unit as a word of its own is refused" rc=2 \
  "$(run "ssh devhost systemctl --user restart \"\\\$'conveyor\\x2dmachine.service'\"" | tail -n 1)"
check "a restart by eval with the \$'...' unit as a word of its own is refused" rc=2 \
  "$(run "eval systemctl --user restart \"\\\$'conveyor\\x2dmachine.service'\"" | tail -n 1)"
check "an is-active over ssh with the \$'...' unit as a word of its own passes" rc=0 \
  "$(run "ssh devhost systemctl --user is-active \"\\\$'conveyor\\x2dmachine.service'\"" | tail -n 1)"
# Bug: ssh keeps its options (an -i path with an apostrophe) and sends only the words after the host, but the guard
# read them joined into the sent text, so the apostrophe hid systemctl and the \$'...' unit got through.
check "a restart over ssh after an -i path with an apostrophe is refused" rc=2 \
  "$(run "ssh -i \"/tmp/o'k\" devhost systemctl --user restart \"\\\$'conveyor\\x2dmachine.service'\"" | tail -n 1)"
# Each shape of ssh's options: flags and a value in one word (-tp 22), a value joined to its option, and --.
check "a stop over ssh after -tp 22, -i joined to a path with an apostrophe and -- is refused" rc=2 \
  "$(run "ssh -tp 22 -i\"/tmp/o'k\" -- devhost systemctl --user stop \"\\\$'conveyor\\x2dmachine.service'\"" | tail -n 1)"
# Bug: OpenSSH reads options again after the host, but the guard read an -i after the host as sent text, so the
# apostrophe in its path hid the restart.
check "a restart over ssh with an -i path with an apostrophe after the host is refused" rc=2 \
  "$(run "ssh devhost -i \"/tmp/o'k\" systemctl --user restart \"\\\$'conveyor\\x2dmachine.service'\"" | tail -n 1)"
# A -- before the host ends ssh's options, so a -i after the host is sent: here it is sent before systemctl.
check "a restart over ssh with -- before the host and a -i word sent before systemctl is refused" rc=2 \
  "$(run "ssh -- devhost -i systemctl restart --user \"\\\$'conveyor\\x2dmachine.service'\"" | tail -n 1)"
# Bug: a -- given as an option's value just before the host ends ssh's options too, but the guard read the -l after
# the host as ssh's, so it skipped the sent `x;systemctl --user` and the restart after it got through.
check "a restart over ssh with -- as the -i value before the host and a sent -l word is refused" rc=2 \
  "$(run "ssh -i -- devhost -l \"x;systemctl --user\" restart \"\\\$'conveyor\\x2dmachine.service'\"" | tail -n 1)"
# A -- after the host ends ssh's options, so an option after it is sent. Bug it catches: a parser that read the -l
# after the -- as ssh's own skipped the sent `x;systemctl --user`, and the restart after it got through. (A -- left in
# the sent text changes no verdict, so no case can show it.)
check "a restart over ssh with -- after the host and a sent -l word is refused" rc=2 \
  "$(run "ssh devhost -- -l \"x;systemctl --user\" restart \"\\\$'conveyor\\x2dmachine.service'\"" | tail -n 1)"
# An option the guard does not know may or may not take the next word, so each text from a word after ssh is read.
check "a restart over ssh after an unknown option and a word with an apostrophe is refused" rc=2 \
  "$(run "ssh -Z \"/tmp/o'k\" devhost systemctl --user restart \"\\\$'conveyor\\x2dmachine.service'\"" | tail -n 1)"
check "an is-active over ssh after an -i path with an apostrophe passes" rc=0 \
  "$(run "ssh -i \"/tmp/o'k\" devhost systemctl --user is-active \"\\\$'conveyor\\x2dmachine.service'\"" | tail -n 1)"
# Bug: a word that held a line end (a decoded $'\n', or a quoted multi-line text) was read as several words, so the
# command given to bash -c lost its verb, and a line that ends in \ was not joined to the next as bash joins it.
check "a restart in bash -c with a decoded \\ and line end before the verb is refused" rc=2 \
  "$(run "bash -c \$'systemctl --user \\x5c\\nrestart conveyor-machine.service'" | tail -n 1)"
# Bug: the quick check needed the text conveyor-machine in the raw command, so a decoded \ and line end inside the
# name (joined again by bash) made the guard exit before it read the words.
check "a restart in bash -c with a decoded \\ and line end inside the unit name is refused" rc=2 \
  "$(run "bash -c \$'systemctl --user \\x5c\\nrestart conveyor-mach\\x5c\\nine.service'" | tail -n 1)"
check "a restart in bash -c with a quoted \\ and line end before the verb is refused" rc=2 \
  "$(run "bash -c 'systemctl --user \\"$'\n'"restart conveyor-machine.service'" | tail -n 1)"
check "is-active in bash -c with a quoted \\ and line end passes" rc=0 \
  "$(run "bash -c 'systemctl --user \\"$'\n'"is-active conveyor-machine.service'" | tail -n 1)"
check "a restart through a pipe and a relative path is refused" rc=2 \
  "$(run 'true | bin/../systemctl restart conveyor-machine.service' | tail -n 1)"
check "a stop after a here-document is refused" rc=2 \
  "$(run "cat <<'END'
message
END
systemctl stop conveyor-machine.service" | tail -n 1)"
check "separate commands do not combine into a restart" rc=0 \
  "$(run 'systemctl status; echo restart conveyor-machine.service' | tail -n 1)"
check "old Claude settings still refuse a restart" rc=2 \
  "$(HOOK=$SRC/.claude/hooks/machine-service-guard.sh run 'systemctl restart conveyor-machine.service' | tail -n 1)"

# Bug: a guard not registered, or registered with a command that cannot run it, refuses nothing in that session. Each
# registered command is run as Claude Code runs it (bash -c, in a project): the plugin's through shim.sh, in a
# set-up Conveyor project whose pinned engine holds the guard; the card settings' with CLAUDE_PROJECT_DIR at this
# checkout, the engine's own, as cardsettings() pins it (rules.test.sh t_packrules checks that rewrite).
git init -q "$T/proj"; mkdir -p "$T/proj/.conveyor" "$T/data/conveyor/versions/$PIN/conveyor/guards/lib"
jq -n --arg c "$PIN" '{plugin: {commit: $c}}' > "$T/proj/.conveyor/project.json"
cp "$HOOK" "$T/data/conveyor/versions/$PIN/conveyor/guards/"
mkdir -p "$T/data/conveyor/versions/$PIN/conveyor/foreman"
cp "$SRC/conveyor/foreman/lanefast.sh" "$T/data/conveyor/versions/$PIN/conveyor/foreman/"
cp "$SRC/conveyor/guards/lib/"*.sh "$T/data/conveyor/versions/$PIN/conveyor/guards/lib/"
# registered <file>: each blocking PreToolUse Bash command hook of <file> that runs the guard, one a line. Claude Code
# runs an entry as a command only when its type is command.
registered() { jq -r '.hooks.PreToolUse[] | select(.matcher == "Bash") | .hooks[] | select(.type == "command" and .onFailure == "block" and (.command | test("/machine-service-guard\\.sh$"))) | .command' "$1"; }
# via <hook command> <project dir> <command>: rc=<the exit of the hook command on a Bash call of <command>>, after
# its stderr.
via() {
  (cd "$2" && jq -cn --arg c "$3" '{session_id: "s-machine", tool_name: "Bash", tool_input: {command: $c}}' \
    | said_tee | CLAUDE_PROJECT_DIR=$2 bash -c "$1" 2>&1); echo "rc=$?"
}
for f in hooks/hooks.json:"$T/proj" conveyor/card-settings.json:"$SRC"; do
  mapfile -t cmds < <(registered "$SRC/${f%%:*}")
  check "${f%%:*} registers the guard once as a blocking PreToolUse Bash hook" 1 "${#cmds[@]}"
  [ "${#cmds[@]}" = 1 ] || continue
  # The shared hook blocked lane restarts along with main and card restarts.
  if [[ $f == hooks/* ]]; then
    check "main refuses $restart" rc=2 "$(via "${cmds[0]}" "$T/proj" "$restart" | tail -n 1)"
    for lane in research fast; do
      check "$lane allows $restart" rc=0 "$(CONVEYOR_LANE=$lane via "${cmds[0]}" "$T/proj" "$restart" | tail -n 1)"
    done
    check "Research settings allow $restart without a lane flag" rc=0 \
      "$(CONVEYOR_RESEARCH_REPORTS=$T/proj/reports via "${cmds[0]}" "$T/proj" "$restart" | tail -n 1)"
    git -C "$T/proj" add -- .conveyor/project.json &&
      git -C "$T/proj" -c user.name=test -c user.email=test@example.com commit -qm init &&
      git -C "$T/proj" worktree add -q --detach "$T/fast" &&
      git -C "$T/proj" config extensions.worktreeConfig true &&
      git -C "$T/fast" config --worktree protocol.allow never || exit 1
    check "Fast worktree allows $restart without a lane flag" rc=0 "$(via "${cmds[0]}" "$T/fast" "$restart" | tail -n 1)"
  else
    check "card refuses $restart even with an inherited lane flag" rc=2 \
      "$(CONVEYOR_CARD=card CONVEYOR_LANE=fast via "${cmds[0]}" "$SRC" "$restart" | tail -n 1)"
  fi
  out=$(via "${cmds[0]}" "${f#*:}" "systemctl --user stop conveyor-machine.service")
  check "${f%%:*}: its registered command refuses a stop" rc=2 "$(tail -n 1 <<<"$out")"
  check "${f%%:*}: its registered command's refusal names conveyor.sh machine-restart" yes "$(names "$out")"
  check "${f%%:*}: its registered command lets is-active through" rc=0 \
    "$(via "${cmds[0]}" "${f#*:}" "systemctl --user is-active conveyor-machine.service" | tail -n 1)"
done

# Bug (#4687, D3): written_inputs() returned every %WRITTEN file (including a notes file with an apostrophe on
# line 13) when a script run over ssh contained a dynamic read/exec (cat "$F" | bash) or ssh used a variable path.
NOTES_13=$(printf 'line %d\n' $(seq 1 12))$'\ndon\x27t break\n'
THREE_PART_OK="cat > /tmp/d/notes.md <<'EOF'
${NOTES_13}EOF
cat > /tmp/d/script.sh <<'EOF'
systemctl status conveyor-machine.service
cat \"\$F\" | bash
EOF
cd /tmp/d; scp script.sh devhost:/tmp/ && ssh devhost 'bash -s' < script.sh; echo ok"
THREE_PART_BAD="cat > /tmp/d/notes.md <<'EOF'
${NOTES_13}EOF
cat > /tmp/d/script.sh <<'EOF'
systemctl restart conveyor-machine.service
cat \"\$F\" | bash
EOF
cd /tmp/d; scp script.sh devhost:/tmp/ && ssh devhost 'bash -s' < script.sh; echo ok"
THREE_PART_VAR_OK="cat > /tmp/d/notes.md <<'EOF'
${NOTES_13}EOF
cat > /tmp/d/script.sh <<'EOF'
systemctl status conveyor-machine.service
EOF
cd /tmp/d; scp script.sh devhost:/tmp/ && ssh devhost 'bash -s' < \"\$REL\"; echo ok"
THREE_PART_VAR_BAD="cat > /tmp/d/notes.md <<'EOF'
${NOTES_13}EOF
cat > /tmp/d/script.sh <<'EOF'
systemctl restart conveyor-machine.service
EOF
cd /tmp/d; scp script.sh devhost:/tmp/ && ssh devhost 'bash -s' < \"\$REL\"; echo ok"
check "three-part script passes bash -n" 0 "$(bash -n <<<"$THREE_PART_OK" 2>&1; echo $?)"
check "three-part script with apostrophe in notes heredoc passes" rc=0 "$(run "$THREE_PART_OK")"
check "three-part script with restart in ssh script is refused" rc=2 "$(run "$THREE_PART_BAD" | tail -n 1)"
check "three-part script with variable ssh redirect and apostrophe in notes passes" rc=0 "$(run "$THREE_PART_VAR_OK")"
check "three-part script with variable ssh redirect and restart is refused" rc=2 "$(run "$THREE_PART_VAR_BAD" | tail -n 1)"
# Bug (E1): a script run via a variable path must still be refused when it runs restart before a trailing unclosed quote or heredoc.
E1_QUOTE="cat > /tmp/run.sh <<'EOF'
systemctl restart conveyor-machine.service
exit 0
'
EOF
F=/tmp/run.sh; bash \"\$F\""
E1_HEREDOC="cat > /tmp/run.sh <<'EOF'
systemctl restart conveyor-machine.service
cat <<END
EOF
F=/tmp/run.sh; bash \"\$F\""
check "E1 restart before unclosed quote via variable path is refused" rc=2 "$(run "$E1_QUOTE" | tail -n 1)"
check "E1 restart before unclosed heredoc via variable path is refused" rc=2 "$(run "$E1_HEREDOC" | tail -n 1)"
# Bug (E2): reassigning a variable path must not hide a restart written to another file.
E2_REASSIGN="S=/tmp/a.sh; cat > \"\$S\" <<'EOF'
echo safe
EOF
cat > /tmp/b.sh <<'EOF'
systemctl restart conveyor-machine.service
EOF
S=/tmp/b.sh; bash \"\$S\""
check "E2 reassigned variable path running restart is refused" rc=2 "$(run "$E2_REASSIGN" | tail -n 1)"

echo; echo "$PASS passed, $FAIL failed"; [ "$FAIL" -eq 0 ]
