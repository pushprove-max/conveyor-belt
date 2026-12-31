#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 60
# Engine cases (#4665 slice 1): verify .conveyor/no-browser-tests.sh enforces the per-terminal browser policy
# (exact-path exemption for the browser launcher module, bin/ scanning, rejection of test invocations of the browser
# CLI, daemon module and launcher module, the fake-CDP test exact-path exemption, and existing picture-command rules).
# Guarded tokens are built from pieces so this file needs no exemption from the guard it tests.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/packrunners.sh" # packcopy()

tbg_init() {
  TBG_BR=bro; TBG_BR+=wser
  TBG_CB1=cb; TBG_CB2=$TBG_BR; TBG_CB="$TBG_CB1-$TBG_CB2"
  TBG_CB_ESC=cb; TBG_CB_ESC+='\x2d'; TBG_CB_ESC+="$TBG_BR"
  TBG_BD_MOD="${TBG_BR}d"; TBG_BD="${TBG_BD_MOD}.py"
  TBG_LP_MOD=launch; TBG_LP="${TBG_LP_MOD}.py"
  TBG_LP_ESC=launch; TBG_LP_ESC+='\x2e'; TBG_LP_ESC+=py
  TBG_SH=sh; TBG_SH+=ots
  TBG_HD=--head; TBG_HD+=less
  TBG_PW=play; TBG_PW+=wright
  TBG_CL=chrom; TBG_CL+=ium.launch
  TBG_LP_PATH="conveyor/$TBG_BR/$TBG_LP"
  TBG_SH_PATH="conveyor/commands/$TBG_SH.sh"
  TBG_SH_TEST="conveyor/tests/${TBG_SH}cmd.test.sh"
  TBG_CDP_TEST=".claude/scripts/__tests__/dashboard-term-$TBG_BR.test.py"
  setup '[]'
  packcopy .conveyor/no-browser-tests.sh conveyor/guards/lib/shell-words.sh
}

tbg_put() { # <relpath> <content>
  mkdir -p "$R/${1%/*}" && printf '%s\n' "$2" > "$R/$1" && git -C "$R" add -f "$1" || fail "cannot stage $1"
}

tbg_rm() { # <relpath>
  git -C "$R" rm -fq -- "$1" || fail "cannot remove $1"
}

tbg_run() {
  (cd "$R" && bash .conveyor/no-browser-tests.sh 2>&1)
}

# Bug it catches: the exact-path exemption for the terminal browser launcher module is missing or too broad,
# allowing sibling modules, suffix variants, or nested copies to carry browser launch strings unchecked.
t_tbglaunchpyexempt() {
  local out bad p
  tbg_init
  tbg_put "$TBG_LP_PATH" "$(printf '%s\n' "$TBG_HD" "$TBG_PW" "$TBG_CL")"
  out=$(tbg_run) || fail "exact launcher path should be exempt: $out"
  for p in "conveyor/browser/$TBG_BD" "$TBG_LP_PATH.bak" "conveyor/browser/sub/$TBG_LP"; do
    tbg_put "$p" "$TBG_HD"
    bad=0; out=$(tbg_run) || bad=1
    [ "$bad" = 1 ] && grep -qF "$p:1:" <<<"$out" \
      || fail "non-exempt path $p should fail and be named: $out"
    tbg_rm "$p"
  done
}

# Bug it catches: bin/ is missing from the guard's scanned folders, so a wrapper or script under bin/ carrying
# browser launch strings passes unchecked.
t_tbgbinscanned() {
  local out bad
  tbg_init
  tbg_put "bin/cb-sample" "#!/usr/bin/env bash"$'\n'"exec chrome $TBG_HD"
  bad=0; out=$(tbg_run) || bad=1
  [ "$bad" = 1 ] && grep -qF "bin/cb-sample:2:" <<<"$out" \
    || fail "guard must scan bin/ and name the matching line: $out"
  tbg_put "bin/cb-sample" "#!/usr/bin/env bash"$'\n'"echo ok"
  out=$(tbg_run) || fail "clean file under bin/ should pass: $out"
}

# Bug it catches: a test file invokes the browser CLI, daemon module, or launcher module directly, via Python import
# or -m, with quotes, or via ANSI-C quotes inside command substitutions/backquotes (escaped so pass 1 cannot match
# and a broken backquote unescape in check_ansi fails this test); or the boundary regex rejects unrelated lookalikes.
t_tbgrejectbrowsercmds() {
  local out bad line
  tbg_init
  for line in "bin/$TBG_CB open http://example.com" "python3 conveyor/$TBG_BR/$TBG_BD" "python3 $TBG_LP_PATH" \
    "$TBG_CB1'-'$TBG_CB2 status" \
    "from $TBG_BR import $TBG_LP_MOD" \
    "from conveyor.$TBG_BR import $TBG_BD_MOD" \
    "import conveyor.$TBG_BR" \
    "import $TBG_BR as b" \
    "subprocess.run([\"python3\", \"-m\", \"conveyor.$TBG_BR.$TBG_BD_MOD\"])" \
    "subprocess.run([\"python3\", \"-m\", \"$TBG_BR.$TBG_LP_MOD\"])" \
    "out=\"\$(printf %s \"'\"; python3 conveyor/$TBG_BR/\$'$TBG_LP_ESC')\"" \
    "out=\"\`bin/\\\$'$TBG_CB_ESC' status\`\""; do
    tbg_put "conveyor/tests/x.test.sh" "$line"
    bad=0; out=$(tbg_run) || bad=1
    [ "$bad" = 1 ] && grep -qF "conveyor/tests/x.test.sh:1:" <<<"$out" \
      || fail "guard passed test invoking manager ($line): $out"
  done
  tbg_put "conveyor/tests/x.test.sh" "$(printf '%s\n' "my-$TBG_CB" "pre$TBG_LP" "${TBG_CB}2" "${TBG_LP}c" "pre$TBG_BD_MOD" "my_${TBG_BR}.$TBG_LP_MOD" "import ${TBG_BR}_utils")"
  out=$(tbg_run) || fail "boundary regex rejected unrelated lookalike identifiers: $out"
}

# Bug it catches: Python unit tests under conveyor/pylib/tests/ or conveyor/pylib/foreman/tests/ and shell unit tests
# under conveyor/unit/*.unit.sh were skipped by the manager check, letting them invoke the CLI or modules unchecked.
t_tbgunittestsscanned() {
  local out bad p line
  tbg_init
  for p in "conveyor/pylib/tests/test_$TBG_BR.py" "conveyor/pylib/tests/sub/test_$TBG_BR.py" \
    "conveyor/pylib/foreman/tests/test_$TBG_BR.py" "conveyor/unit/$TBG_BR.unit.sh"; do
    case $p in
      *.py) line="subprocess.run([\"bin/$TBG_CB\", \"open\", \"http://example.com\"])" ;;
      *) line="python3 $TBG_LP_PATH" ;;
    esac
    tbg_put "$p" "$line"
    bad=0; out=$(tbg_run) || bad=1
    [ "$bad" = 1 ] && grep -qF "$p:1:" <<<"$out" \
      || fail "guard did not scan unit test $p for manager invocation: $out"
    tbg_rm "$p"
  done
}

# Bug it catches: the fake-CDP test exact-path exemption either blocks its own mocked manager calls, exempts it from
# the real-browser pattern scan or the picture-command check, or leaks to similarly named test files.
t_tbgfakecdpexception() {
  local out bad p
  tbg_init
  local ok_body
  ok_body=$(printf '%s\n' "bin/$TBG_CB status" "python3 conveyor/browser/$TBG_BD" "python3 $TBG_LP_PATH")
  tbg_put "$TBG_CDP_TEST" "$ok_body"
  out=$(tbg_run) || fail "fake-CDP test path should allow manager invocations: $out"
  tbg_put "$TBG_CDP_TEST" "$ok_body"$'\n'"$TBG_HD"
  bad=0; out=$(tbg_run) || bad=1
  [ "$bad" = 1 ] && grep -qF "$TBG_CDP_TEST:4:" <<<"$out" \
    || fail "fake-CDP test path must still fail real-browser strings: $out"
  tbg_put "$TBG_CDP_TEST" "$ok_body"$'\n'"bash conveyor/conveyor.sh $TBG_SH a b"
  bad=0; out=$(tbg_run) || bad=1
  [ "$bad" = 1 ] && grep -qF "$TBG_CDP_TEST:4:" <<<"$out" \
    || fail "fake-CDP test path must still fail picture-command invocations: $out"
  tbg_rm "$TBG_CDP_TEST"
  for p in "$TBG_CDP_TEST.bak" ".claude/scripts/__tests__/other-browser.test.py"; do
    tbg_put "$p" "bin/$TBG_CB status"
    bad=0; out=$(tbg_run) || bad=1
    [ "$bad" = 1 ] && grep -qF "$p:1:" <<<"$out" \
      || fail "non-exempt test path $p should fail on manager invocation: $out"
    tbg_rm "$p"
  done
}

# Bug it catches: adding the terminal browser rules regresses the existing picture-command exact-path exemptions,
# lets its stub test invoke the terminal browser manager or real-browser strings, or weakens rejection in other tests.
t_tbgshotsrules() {
  local out bad
  tbg_init
  tbg_put "$TBG_SH_PATH" "$TBG_HD"
  tbg_put "$TBG_SH_TEST" "bash conveyor/conveyor.sh $TBG_SH a b"
  out=$(tbg_run) || fail "existing picture-command exemptions should still pass: $out"
  tbg_put "$TBG_SH_TEST" "$(printf '%s\n' "bash conveyor/conveyor.sh $TBG_SH a b" "bin/$TBG_CB status")"
  bad=0; out=$(tbg_run) || bad=1
  [ "$bad" = 1 ] && grep -qF "$TBG_SH_TEST:2:" <<<"$out" \
    || fail "picture-command test must not be exempt from manager invocations: $out"
  tbg_put "$TBG_SH_TEST" "$(printf '%s\n' "bash conveyor/conveyor.sh $TBG_SH a b" "$TBG_HD")"
  bad=0; out=$(tbg_run) || bad=1
  [ "$bad" = 1 ] && grep -qF "$TBG_SH_TEST:2:" <<<"$out" \
    || fail "picture-command test must not be exempt from real-browser strings: $out"
  tbg_rm "$TBG_SH_TEST"
  tbg_put "conveyor/tests/other.test.sh" "bash conveyor/conveyor.sh $TBG_SH a b"
  bad=0; out=$(tbg_run) || bad=1
  [ "$bad" = 1 ] && grep -qF "conveyor/tests/other.test.sh:1:" <<<"$out" \
    || fail "other test files must still fail on picture-command invocation: $out"
  tbg_rm "conveyor/tests/other.test.sh"
  tbg_put "$TBG_SH_PATH.bak" "$TBG_HD"
  bad=0; out=$(tbg_run) || bad=1
  [ "$bad" = 1 ] && grep -qF "$TBG_SH_PATH.bak:1:" <<<"$out" \
    || fail "suffix variant of picture-command file must still fail: $out"
}
