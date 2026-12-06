#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: codediff() (lib/card.sh), the declarations a card loads when it moves to new engine code, and
# codedecl(), which reads each one with no process. Each case loads two small engine folders of its own (cdtree), not
# the real engine, and calls the functions from card.sh directly, in a subshell.
# The runner, ../conveyor.test.sh, sources this file after the shared setup (lib.sh) and runs its cases; run alone, this
# file runs its own cases through the runner.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# An engine folder in the form codeload() loads: <records.sh text> is its one file with code; <records.sh text> that
# ends in `return 1` makes the load fail.
cdtree() { # <folder> <records.sh text>
  mkdir -p "$1/lib" "$1/commands" && : > "$1/lib/portable.sh" && : > "$1/lib/paths.sh" && : > "$1/commands/serve.sh" \
    && printf '%s\n' "$2" > "$1/lib/records.sh"
}
# The two folders: new differs from old in a function, a capital variable, a read-only variable and an array of two
# items, one of several lines; cdx_same and CDX_SAME are the same in both. Prints the old and new folder.
cdpair() {
  local a=$T/$CASE/old b=$T/$CASE/new
  cdtree "$a" $'declare -g CDX_FOO=1 CDX_RO=1 CDX_SAME=x\ndeclare -ga CDX_LIST=(a $\'b\\nc\')\ncdx_fn() { echo old; }\ncdx_same() { echo same; }' \
    && cdtree "$b" $'declare -g CDX_FOO=2 CDX_SAME=x\ndeclare -gr CDX_RO=2\ndeclare -ga CDX_LIST=(a $\'b\\nd\')\ncdx_fn() { echo new; }\ncdx_same() { echo same; }' \
    && echo "$a $b"
}
cdfuncs() { sed -n '/^codeload() {/,/^}/p;/^codediff() {/,/^}/p;/^codedecl() {/p' "$SRC/lib/card.sh"; } # codedecl() is one line

# Bug: codediff() read each declaration with $(declare ...), so the new reader must give the same load file byte for
# byte: the changed function, capital variable and array, and not the read-only variable, which a load cannot set
# again. Its scratch file must go on every way out: a scratch file left at each card start fills the temp folder.
t_codediffsame() {
  local a b out want
  read -r a b < <(cdpair) && [ -n "$b" ] || fail "the two engine folders were not made"
  cdtree "$T/$CASE/bad" $'cdx_fn() { echo bad; }\nreturn 1'
  # HERE: codeload() sets it to the folder it loads, so it differs too.
  want=$'declare -g CDX_FOO="2"\ndeclare -ga CDX_LIST=([0]="a" [1]=$\'b\\nd\')\ndeclare -g HERE="'"$b"$'"\ncdx_fn () \n{ \n    echo new\n}'
  out=$(mkdir -p "$T/$CASE/tmp" && export TMPDIR=$T/$CASE/tmp && eval "$(cdfuncs)" && codediff "$a" "$b" \
    && [ -z "$(ls -A "$TMPDIR")" ] && echo ok-scratch)
  [ "$out" = "$want"$'\nok-scratch' ] || fail "codediff() of two trees did not give the load file it gave with \$(declare ...), or left a scratch file; want:
$want
ok-scratch
got:
$out"
  # A load fails in two shapes: its file returns 1 (bad), or it exits the shell (gone), as records.sh does when a file
  # it sources does not load: no scratch file may be there then. Each call runs in a subshell, as the exit ends it.
  cdtree "$T/$CASE/gone" $'cdx_fn() { echo gone; }\nexit 1'
  out=$(export TMPDIR=$T/$CASE/tmp && eval "$(cdfuncs)" && for f in bad gone; do
      ( codediff "$a" "$T/$CASE/$f" ); echo "second $f=$?"; ( codediff "$T/$CASE/$f" "$b" ); echo "first $f=$?"
    done && ls -A "$TMPDIR")
  [ "$out" = $'second bad=1\nfirst bad=1\nsecond gone=1\nfirst gone=1' ] \
    || fail "a failed load of either folder, by return or by exit, must fail and leave no scratch file in TMPDIR; got: $out"
}

# Bug: each $(declare ...) in codediff() forked the whole shell, about 6,000 times a call. Under `set -T` a DEBUG trap
# runs in each command substitution too, so it records each declare that runs in a process other than the caller's.
t_codediffnofork() {
  local a b out
  read -r a b < <(cdpair) && [ -n "$b" ] || fail "the two engine folders were not made"
  out=$(eval "$(cdfuncs)"; log=$T/$CASE/forked; me=$BASHPID; : > "$log"; set -T # lint-traps: me is this subshell's PID while it runs, for the trap's check
    trap '[[ $BASH_COMMAND != declare\ * || $BASHPID == "$me" ]] || printf "%s\n" "$BASH_COMMAND" >> "$log"' DEBUG
    codediff "$a" "$b" > "$T/$CASE/diff"; s=$?; n=$(wc -l < "$log")
    : "$(declare -p HOME)"; trap - DEBUG; set +T # the check the trap can see: this one declare runs in a child process
    echo "status=$s before=$n after=$(wc -l < "$log") lines=$(wc -l < "$T/$CASE/diff")")
  [ "$out" = "status=0 before=0 after=1 lines=7" ] \
    || fail "codediff() must give its 7 lines (t_codediffsame's) and run no declare in another process (before=0), and the trap must see one that does (after=1); got: $out; forked: $(head -5 "$T/$CASE/forked")"
}

# Bug: a command substitution drops every newline at the end of its output and keeps those inside; codedecl() must
# give the same text and status, or codediff() sees a change where there is none, or misses one.
t_codedecl() {
  local out
  # shellcheck disable=SC2034 # the CDX_ variables are read by name, through declare -p
  out=$(eval "$(cdfuncs)"; t=$T/$CASE/scratch
    eval $'cdx_blank() {\n  echo x\n\n\n}'
    CDX_LINES=$'one\ntwo\n\nthree\n\n'; CDX_ITEMS=($'a\n' '' $'b\n\nc'); CDX_EMPTY=''
    for c in "-f cdx_blank" "-p CDX_LINES" "-p CDX_ITEMS" "-p CDX_EMPTY" "-p CDX_NONE" "-f cdx_none"; do
      w=$(declare $c 2>/dev/null); ws=$?; codedecl $c "$t" 2>/dev/null; s=$?
      [ "$d" = "$w" ] && [ "$s" = "$ws" ] || echo "$c: got status $s [$d], want status $ws [$w]"
    done
    # A scratch file declare cannot write still holds the last name's text: it must not become this name's.
    codedecl -p CDX_LINES "$t"; chmod a-w "$t"; codedecl -p CDX_EMPTY "$t" 2>/dev/null; s=$?; chmod u+w "$t"
    [ "$s" != 0 ] && [ -z "$d" ] || echo "a scratch file declare could not write gave status $s [$d]"
    echo checked)
  # checked: the last line, so a subshell that ends early (set -u, when codedecl() never sets d) fails the case too.
  [ "$out" = checked ] || fail "codedecl() did not give what \$(declare ...) gives, or the checks ended early: ${out:-no output}"
}
