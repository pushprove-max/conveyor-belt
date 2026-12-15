#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# shell-words.sh: seg_words_into (the words in SEG_WORDS, read in-process by .conveyor/no-browser-tests.sh) and
# seg_words (the same words as a NUL stream, read by the hooks) must split a text alike. Bugs it catches: a split
# that changes when the tokenizer moved into seg_words_into (a quoted, escaped or ANSI-C word read another way), and
# a seg_words wrapper whose stream is not the array: one that prints a stray NUL (an extra empty word) for a text
# with no words, or drops the empty word of `''`.
set -u
. "$(dirname "${BASH_SOURCE[0]}")/../../../conveyor/guards/lib/shell-words.sh" || { echo "FAIL shell-words.sh could not be sourced"; exit 1; }
hex() { od -An -tx1 | tr -d ' \n'; }
rc=0
# check <text> <expected word>...: SEG_WORDS holds the expected words, and seg_words prints them with NULs.
check() {
  local text=$1 got want; shift
  seg_words_into "$text"
  got=$(declare -p SEG_WORDS); got=${got#*=}
  local -a exp=("$@"); want=$(declare -p exp); want=${want#*=}
  [ "$got" = "$want" ] || { echo "FAIL seg_words_into $(shq "$text"): SEG_WORDS $got, wanted $want"; rc=1; return; }
  got=$(seg_words "$text" | hex)
  want=$([ $# = 0 ] || printf '%s\0' "$@" | hex)
  [ "$got" = "$want" ] || { echo "FAIL seg_words $(shq "$text"): stream $got, wanted $want"; rc=1; return; }
  echo "ok   $(shq "$text")"
}
check "rg 'foo bar' src" rg 'foo bar' src
check 'echo "a \"b\" \$c \x" d' echo 'a "b" $c \x' d
check 'a\ b c\$d' 'a b' 'c$d'
check "bash \$'\\x73hots' \$\"run\" x" bash shots run x
check "printf \$'a\\nb'" printf $'a\nb'
check "x '' y" x '' y
check $'one \\\ntwo\nthree' one two three
check 'echo foo>out 2>err' echo foo '>out' '2>err'
check ''
check '   '
exit "$rc"
