#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# The Foreman's filing hook (foreman.sh filing, filing-cause.sh) reads a `case` in a `$(...)` part as Bash does: the
# `)` that ends a pattern (`case x in x) :;; esac`) ends no part, so the part ends at its own `)`.
# Bug caught: each scanner (uncommented, unquoted, filing_cmd, toplevel) took the pattern's `)` as the end of the part,
# so a `## Cause` shell comment after it in a `"...$(...)..."` body counted as the Cause section and let the issue through.
set -uo pipefail
SRC=$(cd "$(dirname "$0")" && pwd -P)
B=$(mktemp -d) || exit 1
trap 'rm -rf "$B"' EXIT
cd "$B" || exit 1
unset CONVEYOR_FOREMAN CONVEYOR_FOREMAN_DIR CONVEYOR_FOREMAN_ASK CONVEYOR_LANE CONVEYOR_MAIN CONVEYOR_MACHINE_ID CLAUDE_PROJECT_DIR
# case_ <name>: a project alpha and a host file naming it.
case_() {
  T=$B/$1 M=$B/$1/alpha CASE=$1
  export XDG_CONFIG_HOME=$T/config HOME=$T/home CONVEYOR_FOREMAN_DIR=$T/fd CONVEYOR_MAIN=$M
  export CONVEYOR_FOREMAN_ASK="echo \"\$CONVEYOR_REPO \$CONVEYOR_CMD\" >> $T/calls; case \$CONVEYOR_CMD in control) echo '{\"start\":\"queue\"}' ;; esac"
  mkdir -p "$XDG_CONFIG_HOME/conveyor" "$HOME" "$T/fd" && git init -q "$M" \
    && jq -n --arg m "$M" '{records: [{repo: "alpha", main: $m}]}' > "$XDG_CONFIG_HOME/conveyor/host.json" || fail "the fixture was not made"
}
fail() { echo "FAIL [$CASE]: $*" >&2; exit 1; }
# hook <command>: foreman.sh filing's output for the command as the Foreman's PreToolUse hook sees it.
hook() { (cd "$M" && jq -cn --arg c "$1" '{session_id: "s1", tool_use_id: "x", hook_event_name: "PreToolUse", tool_input: {command: $c}}' | CONVEYOR_FOREMAN=1 bash "$SRC/foreman.sh" filing 2>&1); }
# refused <command> [<what>]: the hook refuses it for its missing Cause section; <what> names the issue in the failure.
refused() {
  out=$(hook "$1")
  jq -e '.hookSpecificOutput.permissionDecision == "deny" and (.hookSpecificOutput.permissionDecisionReason | test("## Cause"))' <<<"$out" >/dev/null \
    || fail "${2:-a fix issue whose only Cause heading is a shell comment} was not refused; command: $1; output: $out"
}
# lastonly: 0 when $out is only the Done-when refusal (no_donewhen), the last check, after the one these cases check
# (filing-donewhen.test.sh checks that one).
lastonly() { jq -e '.hookSpecificOutput.permissionDecisionReason | startswith("Not run: each issue you file needs one \"## Done when\" section")' <<<"$out" >/dev/null; }
# filed <command>: the hook lets it through with no word, or with lastonly.
filed() { out=$(hook "$1"); [ -z "$out" ] || lastonly || fail "an issue with its own Cause section and benefit line was refused; command: $1; output: $out"; }
G='gh issue create --label bug --title Example --body "The form fails.'

# uncommented: the issue's proof. The `## Cause` line after the pattern's `)` is a comment in the part, not body text;
# also after a `(x)` pattern, two cases, a here-document, and an `esac` that is a word of `echo`, not the case's end.
# A `case` split by a line continuation (`ca\<newline>se`) is still `case` to Bash: the scanners read it as two words.
# A backslash and a newline in a single quote are text: uncommented joined `es\<newline>ac` there into an `esac`.
t_comment() {
case_ comment
refused "$G"$'\n$(case x in x) :;; esac\n## Cause\n)\nBenefit: y"'
refused "$G"$'\n$(ca\\\nse x in x) :;; esac\n## Cause\n)\nBenefit: y"'
refused "$G"$'\n$(case \'x; es\\\nac y\' in *) :;; esac\n## Cause\n)\nBenefit: y"'
# A substitution in the case word is part of the word: opencase read its `(` where `in` must come and closed the case.
refused "$G"$'\n$(case $(printf x) in x) :;; esac\n## Cause\n)\nBenefit: y"'
refused "$G"$'\n$(case `printf x` in x) :;; esac\n## Cause\n)\nBenefit: y"'
# A backquote part in a quoted case word is quoted text: uncommented read it raw, so the case closed at `x)`.
refused "$G"$'\n$(case "`printf x`" in x) :;; esac\n## Cause\n)\nBenefit: y"'
refused "$G"$'\n$(case x in (x) :;; esac\n## Cause\n)\nBenefit: y"'
refused "$G"$'\n$(case x in x) :;; esac; case y in y) :;; esac\n## Cause\n)\nBenefit: y"'
refused "$G"$'\n$(cat <<EOF\nx\nEOF\ncase x in x) :;; esac\n## Cause\n)\nBenefit: y"'
refused "$G"$'\n$(case x in x) echo esac;; esac\n## Cause\n)\nBenefit: y"'
}

# filing_cmd: the `;;` in the part is no end of the gh command, so a real Cause section after the part's own `)` counts;
# also after an empty part and after a `case` that is a word of `echo` (no case is open, so its `)` ends the part).
# With two arms the case stays open after the first `;;`: filing_cmd read only the text after it, so `z)` ended the part.
t_after() {
case_ after
filed "$G"$'\n$(case x in x) echo y;; esac)\n## Cause\nThe cache is stale.\nBenefit: y"'
filed "$G"$'\n$(case x in x) echo y;; z) :;; esac)\n## Cause\nThe cache is stale.\nBenefit: y"'
# A `case` in a pattern (`z|case)`) opens no case: filing_cmd counted it, so the part never ended and the Cause section
# of a later command's here-document was read as the issue's.
refused "gh issue create --label bug --title Example --body 'The form fails.' \$(case x in x) :;; z|case) :;; esac); cat <<'EOF'"$'\n## Cause\nThe cache is stale.\nBenefit: y\nEOF' 'a fix issue whose only Cause section is in a later command'
filed "$G"$'\n$()\n## Cause\nThe cache is stale.\nBenefit: y"'
filed "$G"$'\n$(echo case)\n## Cause\nThe cache is stale.\nBenefit: y"'
}

# unquoted: a `<<EOF` after the pattern's `)` is a here-document in the part, so its `## Cause` line is body text.
t_heredoc() {
case_ heredoc
filed 'gh issue create --label bug --title Example --body "$(case x in x) :;; esac'$'\ncat <<EOF\n## Cause\nThe cache is stale.\nBenefit: y\nEOF\n)"'
}

# toplevel: a `--body-file` after the pattern's `)` is in the part, not an option of the gh command, so the command's
# own body file is read: c.md has a Cause section, n.md has none. The part prints nothing (`:`), so its `--body-file`
# is no argument of gh at all.
t_bodyfile() {
case_ bodyfile
printf '## What happens now\nx\n## Cause\ny\nBenefit: z\n' > "$M/c.md"
printf '## What happens now\nx\nBenefit: z\n' > "$M/n.md"
filed 'gh issue create --label bug --title Example $(case x in x) : --body-file n.md;; esac) --body-file c.md'
refused 'gh issue create --label bug --title Example $(case x in x) : --body-file c.md;; esac) --body-file n.md'
}

# pipe_start, called directly on odd text: empty, a command at 0, two pipelines, `;;`, `&&` then `||`, a command in a
# `$(...)` part (its pipeline starts no earlier than the part), a closed part piped in, and a case pattern's `)` in a
# part, which ends no part. Bug caught: an earlier command's here-document (`cat <<EOF; gh issue create ...`) was read
# as the issue's body; filing-cause-later.test.sh checks that through the hook.
t_pipe() {
CASE=pipe
. "$SRC/filing-cause-case.sh" || fail "filing-cause-case.sh was not sourced"
# starts <text> <at> <want>: pipe_start of the text at the place prints want.
starts() { local got; got=$(pipe_start "$1" "$2"); [ "$got" = "$3" ] || fail "pipe_start of '$1' at $2 printed '$got', not $3"; }
starts '' 0 0
starts 'gh x' 0 0
starts 'a | b; c | gh x' 11 6
starts 'a;; gh x' 4 3
starts 'a && b || gh x' 10 9
starts 'x=$(a; b | gh x) | c' 11 6
starts '$(a) | gh x' 7 0
starts '$(case y in y) a;; esac) | gh x' 27 0
# Bug caught: a command whose output a redirection sends away (`>x`, `&>x`, `>&2`, `>|x`, one in a part it holds) or a
# command two steps back in the pipeline was taken as the one that gives the filing command its stdin.
starts 'a | b | gh x' 8 3
starts 'a >x | gh x' 7 6
starts 'a &>x | gh x' 8 7
starts 'a >&2 | gh x' 8 7
starts 'a >|x | gh x' 8 7
starts '(a >x) | gh x' 9 8
starts 'a 2>x 2>>y 2>&1 | gh x' 18 0
starts 'a 2>&3 | gh x' 9 8
}

# piped_from, called directly on odd text: empty, a command at 0, its own command after `;`, a bare `cat` in a `( )`
# with `-`, a here-document and `2>&1`, and a line break after the pipe. Bug caught: a here-document piped into a filing
# command that files an inline body (`--body x`, no stdin body) or into stdin through another command (`wc -l`,
# `cat x.md`, `\cat`) was read as the body; filing-cause-later.test.sh checks that through the hook.
t_pipedfrom() {
CASE=pipedfrom
. "$SRC/filing-cause.sh" || fail "filing-cause.sh was not sourced"
# from <text> <at> <body file> <want> [<end>]: piped_from of the text at the place, with that body file (and end), prints want.
from() { local got; got=$(piped_from "$1" "$2" "$3" "${5-}"); [ "$got" = "$4" ] || fail "piped_from of '$1' at $2 with body file '$3' and end '${5-}' printed '$got', not $4"; }
from '' 0 - 0
from 'gh x' 0 '' 0
from 'a; gh x' 3 '' 2
from 'cat <<EOF | gh x' 11 - 0
from '(cat - <<A 2>&1) |'$'\n''gh x' 19 - 0
from 'cat <<EOF | gh x' 11 '' 11
from 'cat <<EOF | gh x' 11 b.md 11
from 'wc -l <<EOF | gh x' 13 - 13
from 'cat x.md <<EOF | gh x' 16 - 16
from '\cat <<EOF | gh x' 12 - 12
from 'cat <<EOF | wc -l | gh x' 19 - 19
# Bug caught: a second stdin redirection (on `cat`, or `<<` or `<<<` on the filing command up to <end>) replaces the
# piped here-document, as Bash gives stdin only the last one; a `<<` after <end> is another command's.
from 'cat <<A <<B | gh x' 14 - 14
from 'cat <<A <<<x 2>&1 | gh x' 20 - 20
from '(cat - <<A <<<x) |'$'\n''gh x' 19 - 19
from 'cat <<A | gh x <<B' 10 - 10
from 'cat <<A | gh x <<<y' 10 - 10
from 'cat <<A | gh x; cat <<B' 10 - 0 14
# Bug caught: a `<<` in the filing command's own `$(...)` part (a title's `"$(cat <<T)"`) gives gh no stdin, yet it
# was read as one, so the piped body was dropped; one in a backquote part is the same.
from 'cat <<A | gh x --title "$(cat <<T)" --body-file -' 10 - 0
from 'cat <<A | gh x --title "`cat <<T`" --body-file -' 10 - 0
# Bug caught: two `< file` redirections on the filing command (no `<<`) replace the piped here-document too.
from 'cat <<A | gh x < a < b' 10 - 10
# Bug caught (E1): a stdin redirection on the filing command other than `<<` (`0>&3`, `<&3`, `0<x`) replaces the piped
# here-document; one of another fd (`3<x`, `2>&1`) does not.
from 'cat <<A | gh x 3<y 0>&3' 10 - 10
from 'cat <<A | gh x <&3' 10 - 10
from 'cat <<A | gh x 0<y' 10 - 10
from 'cat <<A | gh x 3<y 2>&1' 10 - 0
}

# stdin_reds, called directly on odd text (as piped_from is given it: quoted text made x): none, each form it reads,
# two, a `<(...)` and a `<` in a `$(...)`, a line continuation, a later command, and each form it cannot read. Bug
# caught: the fallback read a here-string or a first `< file` as the body when Bash gives stdin a later one;
# filing-cause-later.test.sh checks that through the hook.
t_stdinreds() {
CASE=stdinreds
. "$SRC/filing-cause.sh" || fail "filing-cause.sh was not sourced"
# sr <text> <want> [<at> <end>]: stdin_reds of the text (from 0 to its end by default) prints want.
sr() { local got; got=$(stdin_reds "$1" "${3:-0}" "${4:-${#1}}"); [ "$got" = "$2" ] || fail "stdin_reds of '$1' from ${3:-0} to ${4:-${#1}} printed '$got', not $2"; }
sr '' 0
sr 'gh x' 0
sr 'gh x <(a) --title $(cat <y)' 0
sr 'gh x < a.md' 1
sr 'gh x <a.md' 1
sr 'gh x <<A' 1
sr "gh x <<-'A'" 1
sr 'gh x <<<xx' 1
sr 'gh x -<<<xx' 1
sr 'gh x <\'$'\n''<<b' 1
sr 'gh x <<A; cat <<B' 1 0 9
sr 'gh x < a <<A' 2
sr 'gh x <<A <<<b' 2
sr 'gh x < a < b < c' 3
sr 'gh x 3<<A' odd
sr 'gh x <&3' odd
sr 'gh x <>y' odd
sr 'gh x <<$w' odd
sr 'gh x a.md<y' odd
sr 'gh x <<<<y' odd
# Bug caught: a `<` or `<<<` of another fd (`3<y`) was read as a stdin form it cannot read, so a piped body or a sole
# `< file` beside it was refused; fd 0, a word with more than digits and an escaped blank before the digits are stdin.
sr 'gh x 3<y 2>&1' 0
sr 'gh x 3< bad.md < good.md' 1
sr 'gh x 12<<<y <<<z' 1
sr 'gh x 0<y' odd
sr 'gh x -3<y' odd
sr 'gh x Fix\ 3<y' odd
sr 'gh x 3<&0' odd
# Bug caught (E1): a vertical tab, form feed or carriage return was read as a word break, so `Fix<VT>3< bad.md` (one
# word to Bash, which sends bad.md to stdin) was taken as fd 3 and the piped body was checked in its place.
sr $'gh x --title Fix\v3< bad.md' odd
sr $'gh x --title Fix\f3< bad.md' odd
sr $'gh x --title Fix\r3<<<y' odd
sr $'gh x --title Fix\t3< bad.md' 0
}

# stdin_words and filing_cmd's ends, called directly. Bug caught (E2): the refusal of a stdin body that cannot be read
# named no redirection; stdin_words names each as written (a quoted one whole, a long one cut, a `<(...)` none).
# Bug caught (E1): filing_cmd ended the command at the `&` of `2>&1`, `<&3` or `&>x`, so a `<<BAD` after it was no
# redirection of the filing command; a `&`, `&&` and `&&>x` still end it.
t_stdinwords() {
CASE=stdinwords
. "$SRC/filing-cause.sh" || fail "filing-cause.sh was not sourced"
# sw <text> <want>: stdin_words of the text (as filing_part gives it: with its unquoted copy, from 0 to its end) prints want.
sw() { local got; got=$(stdin_words "$1" "$(unquoted "$1")" 0 "${#1}"); [ "$got" = "$2" ] || fail "stdin_words of '$1' printed '$got', not '$2'"; }
sw '' ''
sw 'gh x --title y' ''
sw 'gh x <(a) --title "$(cat <y)"' ''
sw 'gh x < a.md <<BAD' '< a.md, <<BAD'
sw "gh x <<< 'a b <c' 3<&0" "<<< 'a b <c', <&0"
sw "gh x <<<'$(printf '%050d' 0)'" "<<<'$(printf '%036d' 0)..."
sw "gh x <<<'a"$'\n'"b' <<BAD" "<<<'a b', <<BAD"
# at <text> <want>: filing_cmd of the text with `at` prints want (`<place> <length>`).
at() { local got; got=$(filing_cmd "$1" at); [ "$got" = "$2" ] || fail "filing_cmd of '$1' at printed '$got', not '$2'"; }
at 'gh issue create 2>&1 <<B; echo' '0 24'
at 'gh issue create <&3 <<B' '0 23'
at 'gh issue create &>x <<B' '0 23'
at 'gh issue create & echo <<B' '0 16'
at 'gh issue create && echo <<B' '0 16'
at 'gh issue create &&>x <<B' '0 16'
# Bug caught: filing_cmd ended the command at the `|` of `>|` (also with a line continuation between them), so a
# `< bad.md` after it was no redirection of the filing command; a `|` after a blank, `||` and an escaped `\>` still end it.
at 'gh issue create 2>|x <y' '0 23'
at 'gh issue create 2>\'$'\n''|x <y' '0 25'
at 'gh issue create 2>x | cat <y' '0 20'
at 'gh issue create 2>x || cat <y' '0 20'
at 'gh issue create \>| cat <y' '0 18'
# Bug caught: clobber read `\\>|` as an escaped `>`: two backslashes are one literal backslash, so `>|` is a redirection.
at 'gh issue create x\\>|x <y' '0 25'
at 'gh issue create x\\\>| cat <y' '0 21'
# nh <text> <want>: nohere (filing-donewhen.sh) prints want. Bug caught: with no body word, inline_bodies read all the
# text, also a `3<<<` here-string gh never files; each here-string word is left out, one in a quote is text.
nh() { local got; got=$(nohere "$1"); [ "$got" = "$2" ] || fail "nohere of '$1' printed '$got', not '$2'"; }
nh '' ''
nh 'gh x --title y' 'gh x --title y'
nh "gh x 3<<<\$'## W\nA row.' < good.md" 'gh x 3  < good.md'
# Bug caught: a line continuation in `<<<` (outside quotes, as Bash joins it first) hid the here-string; `\\` and then a
# newline is no continuation, and one in single quotes is text.
nh "gh x 3<\\"$'\n'"<<\$'## W\nA row.' < good.md" 'gh x 3  < good.md'
nh "gh x 3<\\"$'\n'"<\\"$'\n'"<w \\"$'\n'"-l bug" 'gh x 3    -l bug'
nh 'gh x a\\'$'\n''b' 'gh x a\\'$'\n''b'
# Bug caught: nohere joined each line continuation, also one in a title (`"Bene\<newline>fit: x"`), which then read
# as a `Benefit:` line of the body; only the here-string's bytes are taken out. Bug caught: a continuation kept as
# written put `Benefit:` at a line start (`"Fix the cache\<newline>Benefit: x"`); each one is now two blanks.
nh 'gh x --title "Bene\'$'\n''fit: x" 3<\'$'\n''<<w' 'gh x --title "Bene  fit: x" 3 '
nh "gh x --title 'a\\"$'\n'"b'" "gh x --title 'a\\"$'\n'"b'"
nh "gh x --title 'a <<<b' 3<<< w <<<\"q r\" -l bug" "gh x --title 'a <<<b' 3    -l bug"
# Bug caught (E4): the word of a here-string ended at an escaped blank, so `$'## W...'` after `x\ ` stayed in the text;
# the word ends where Bash ends it: a backslash pair, a `$(...)`, `${...}` or backquote part is part of it, `\<<<` is
# no here-string, and an unclosed part runs to the end.
nh "gh x 3<<<x\\ \$'## W\nA row.' < good.md" 'gh x 3  < good.md'
nh 'gh x 3<<<a\ b 4<<<c\;d;e' 'gh x 3  4 ;e'
nh 'gh x 3<<<$(printf "a b") -l bug' 'gh x 3  -l bug'
nh 'gh x 3<<<`echo a b` -l bug' 'gh x 3  -l bug'
nh 'gh x 3<<<${v:-a b} -l bug' 'gh x 3  -l bug'
nh 'gh x \<<<w -l bug' 'gh x \<<<w -l bug'
nh 'gh x 3<<<$(a b' 'gh x 3 '
}

# own_heredoc, called directly on odd text (as piped_from is given it: quoted text made x). Bug caught: a here-document
# of the filing command itself was read as the body when gh files an inline body (`--body "It breaks." <<EOF`, no
# `--body-file -`), and every one was read when Bash gives stdin only the last (`<<GOOD <<BAD`); filing-cause-later.test.sh
# checks both through the hook.
t_ownheredoc() {
CASE=ownheredoc
. "$SRC/filing-cause.sh" || fail "filing-cause.sh was not sourced"
# own <text> <body file> <want> [<at> <end>]: own_heredoc of the text (from 0 to its end by default) prints want.
own() { local got; got=$(own_heredoc "$1" "${4:-0}" "${5:-${#1}}" "$2"); [ "$got" = "$3" ] || fail "own_heredoc of '$1' from ${4:-0} to ${5:-${#1}} with body file '$2' printed '$got', not $3"; }
own '' - none
own 'gh x' - none
own 'gh x --title "$(cat <<T)" --body-file -' - none
own 'gh x --body-file - <<A' - body
own "gh x --body-file - <<-'xxx'" - body
own 'gh x --body-file - <\'$'\n''<A' - body
own 'gh x --body-file - <(a) <<A' - body
own 'gh x --body-file - <<A; cat <<B' - body 0 23
own 'gh x --body "xxxxxxxxx" <<A' '' no
own 'gh x --body-file - <<A' b.md no
own 'gh x --body-file - <<A <<B' - no
own 'gh x --body-file - <<A <<<b' - no
own 'gh x --body-file - < y <<A' - no
own 'gh x --body-file - 3<<A' - no
# stdin_redirs lists the stdin redirections Bash gives stdin from (only the last wins), as written, so the filing hook
# reads none of two and names them. Bug caught: `<<<'x' <<A` and `< y <<A` were each read as one body.
redirs() {
  local got; got=$(stdin_redirs "$1" "$(unquoted "$1")" 0 "${#1}")
  [ "$got" = "$2" ] || fail "stdin_redirs of '$1' printed '$got', not '$2'"
}
redirs '' ''
redirs 'gh x --body-file -' ''
redirs 'gh x --body-file - <<A' '<<A'
redirs "gh x --body-file - <<<'a b' <<A" "<<<'a b'"$'\n<<A'
redirs 'gh x --body-file - < y <<A' $'< y\n<<A'
redirs 'gh x --body-file - < y < z <<<x' $'< y\n< z\n<<<x'
redirs 'gh x --body-file - <(a) 3<<A 2<&1 10<y \< z <<A' '<<A'
redirs 'gh x --body-file - 0<y -3<z <&4 <>w;' $'0<y\n<z\n<&4\n<>w'
redirs 'gh x --body-file - <\'$'\n''<<y' '<<<y'
redirs "gh x --body-file - <<<'$(printf 'a%.0s' {1..50})'" "<<<'$(printf 'a%.0s' {1..36})..."
redirs 'gh x --title "$(cat <<T)" --body-file - <<A' '<<A'
# Bug caught: a `>` of fd 0 (`0>&3` copies fd 3 to stdin) was no stdin redirection; one of another fd, or of none, is not.
redirs 'gh x --body-file - 0>&3 00>y 0>>z 0>|v 2>&1 >w 1>u &>t >&2 10>&3 0>(a)' $'0>&3\n00>y\n0>>z\n0>|v'
# Bug caught: an escaped blank (`Fix\ 3<x`) ended the word before `<`, so `<x` was taken as fd 3; `\\ 3<x` is fd 3.
redirs 'gh x --title Fix\ 3<x --body-file - \\ 3<y' '<x'
# Bug caught (E1): a vertical tab or form feed ended the word before `3<`, so `Fix<VT>3< bad.md`, which Bash sends to
# stdin, was taken as fd 3; a tab still ends it.
redirs $'gh x --title Fix\v3< bad.md --body-file - < good.md' $'< bad.md\n< good.md'
redirs $'gh x --title Fix\f3< bad.md --body-file - \t3< y' '< bad.md'
# Bug caught: every `<<WORD` in the filing command was read as the body, also a title's `$(cat <<T)`.
# span <text> <own> <from> <body file> <want>: heredoc_span of the text from 0 to its end prints want (`-`: fails).
span() { local got; got=$(heredoc_span "$1" 0 "${#1}" "$2" "$3" "$4") || got=-; [ "$got" = "$5" ] || fail "heredoc_span of '$1' with own '$2', from '$3' and body file '$4' printed '$got', not $5"; }
span '' none 0 '' -
span 'gh x' none 0 '' -
span 'gh x --title "$(cat <<T)" --body-file - <<A' body 0 - '40 41'
span 'gh x --title "$(cat <<T)" --body-file - <\'$'\n''<A' body 0 - '40 41'
span 'gh x --title "$(cat <<T)" --body-file - <<A' no 0 - -
span 'gh x --title "$(cat <<T)" --body "$(cat <<B)"' none 0 '' '33 45'
span 'gh x --body="$(cat <<A)" -b"$(cat <<B)"' none 0 '' '27 39'
span 'gh x --body \'$'\n''"$(cat <<B)"' none 0 '' '14 26'
span 'ask p testissue t.sh "$(cat <<T)" "$(cat <<B)"' none 0 '' '34 46'
span 'gh x --title "$(cat <<T)" --body-file x.md' none 0 x.md -
span 'gh x --title "$(cat <<T)" --body-file -' none 0 - -
# Bug caught: an option's value that starts with `-b` (`--title -billing`, `-t -b`) was read as the last body option,
# so the real body's here-document was dropped. body_word reads each word as gh does: the value of a value option, a
# word after `--`, joined no-value short options (`-wb`), and an option it does not know, which it refuses (1).
bw() { local got; got=$(body_word "$1") || got=-; [ "$got" = "$2" ] || fail "body_word of '$1' printed '$got', not $2"; }
bw '' -
bw 'gh issue create --title x' -
bw 'gh x --body=xxx --title -billing' '12 15'
bw 'gh x -b yy -t -b' '8 10'
bw 'gh x -t -bz --body w -R -b' '19 20'
bw 'gh x -byy --label=-bz' '7 9'
bw 'gh x -wb yy' '9 11'
bw 'gh x -we -b=yy' '11 14'
bw 'gh x -- -b yy' -
bw 'gh x --body xx --foo -b yy' -
bw 'gh x -z -b yy' -
# Bug caught: a quoted, expanded or escaped word in an option's place (`"--title"` masked as `"xxxxxxx"`, `$o`, `\-t`)
# was skipped as plain, so the title value after it (`-b...`) was read as the body. A plain word or a `NAME=` one is kept.
bw 'gh x --body yy "xxxxxxx" -bzz' -
bw 'gh x --body yy $o -bzz' -
bw 'gh x --body yy \-t -bzz' -
bw 'GH_HOST="xxx" gh issue create.x --body yy' '39 41'
# Bug caught (E1): a redirection after the body (`2>/dev/null`) was refused as no plain word, so a valid body
# here-document was dropped. It and its target are no gh words: a `-b` target is no body option. A joined quote is refused.
bw 'gh x --body yy 2>/dev/null' '12 14'
bw 'gh x --body yy >&2 </dev/null 2>> l.txt' '12 14'
bw 'gh x --body yy 2> -bzz' '12 14'
bw 'gh x --body yy 2>"xxx" -bzz' -
# Bug caught (F2): an escaped blank ended the word, so the `--title` of the target `out\ --title` (one file name to
# Bash) took `-bzz`, the body gh files, as its value; an escaped blank in an option's value hid it the same way.
bw 'gh x --body yy 2> out\ --title -bzz' '33 35'
bw 'gh x --body yy --title a\ -t -bzz' '31 33'
bw 'gh x --body yy \' -
span 'ask p testissue t\ "$(cat <<T)" "$(cat <<B)" "$(cat <<C)"' none 0 '' '45 57'
span 'gh x --body="$(cat <<A)" --title -billing' none 0 '' '12 24'
local p='cat <<A | gh x --title "$(cat <<T)" --body-file -' got
got=$(heredoc_span "$p" 10 "${#p}" none 0 -) && [ "$got" = '0 10' ] || fail "heredoc_span of '$p' from 10, piped from 0, printed '$got', not 0 10"
}

cases=(comment after heredoc bodyfile pipe pipedfrom ownheredoc stdinreds stdinwords)
SEL=${CONVEYOR_SHELL_TEST_CASE:-${cases[*]}}; SEL=${SEL//,/ }
for c in $SEL; do case " ${cases[*]} " in *" $c "*) ;; *) echo "unknown case $c" >&2; exit 2 ;; esac; done
read -ra cases <<<"$SEL"
for c in "${cases[@]}"; do (t_"$c" && : > "$B/$c.passed") > "$B/$c.out" 2>&1 & done
wait
. "$SRC/tests/casesreport-helper.sh"
casesreport "$B" '' "${cases[@]}" || exit 1
echo "ok [filing-cause-case]"
