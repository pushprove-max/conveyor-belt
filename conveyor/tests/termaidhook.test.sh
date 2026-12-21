#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# timeout: 120
# Engine cases: MessageDisplay termaid hook and bin/termaid wrapper (hooks/hooks.json, hooks/termaid.sh, bin/termaid,
# conveyor/vendor/termaid/). Kept in its own file beside doctortermaid.test.sh because no engine test file owns plugin
# termaid entry points.
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"
. "$(dirname "${BASH_SOURCE[0]}")/helpers/doctor.sh"

# Bug: the MessageDisplay hook fails to render a fenced mermaid block through shim.sh, breaks on no-block or non-JSON
# input, fails/prints when Python 3.9+ is absent or python3 is <3.9, or omits the timeout/shim wiring in hooks.json.
t_termaidhook() {
  local root=${SRC%/*} cmd out err=$T/$CASE/err nopy b=$T/$CASE/pybin realpy
  local repo=$T/$CASE/repo xdg=$T/$CASE/xdg shm=$T/$CASE/shm tmp=$T/$CASE/tmp sha=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
  local hook_in='{"hook_event_name":"MessageDisplay","delta":"```mermaid\ngraph LR\n  A-->B\n```\n","message_id":"m1","index":0,"final":true}'
  local plain_in='{"hook_event_name":"MessageDisplay","delta":"hello world\n","message_id":"m2","index":0,"final":true}'

  cmd=$(jq -er '[.hooks.MessageDisplay[].hooks[]] | select(length == 1)[0]
    | select(.type == "command" and .timeout == 10 and .command == "CONVEYOR_HOOK=1 \"${CLAUDE_PLUGIN_ROOT}\"/shim.sh hooks/termaid.sh")
    | .command' "$root/hooks/hooks.json") \
    || fail "hooks/hooks.json does not register one MessageDisplay command hook via shim.sh hooks/termaid.sh (expected 10s)"

  # Run the exact hooks.json command through shim.sh with a pinned engine install pointing at this checkout.
  mkdir -p "$repo/.conveyor" "$xdg/conveyor/versions" "$shm" "$tmp" || fail "fixture dirs were not made"
  git init -q "$repo" || fail "git init failed"
  jq -n --arg c "$sha" '{plugin: {commit: $c}}' > "$repo/.conveyor/project.json" || fail "pack write failed"
  ln -s "$root" "$xdg/conveyor/versions/$sha" || fail "version link failed"

  out=$(CLAUDE_PLUGIN_ROOT="$root" CLAUDE_PROJECT_DIR="$repo" XDG_DATA_HOME="$xdg" CONVEYOR_TEST_SHM="$shm" TMPDIR="$tmp" \
    bash -c "$cmd" <<<"$hook_in" 2>"$err") \
    || fail "MessageDisplay hook failed on mermaid block: $out; stderr: $(cat "$err")"
  [ ! -s "$err" ] || fail "MessageDisplay hook wrote stderr on mermaid block: $(cat "$err")"
  jq -e '.hookSpecificOutput | .hookEventName == "MessageDisplay" and (.displayContent | test("┌.*─.*┐") and contains("│") and contains("└") and contains("┘"))' \
    <<<"$out" >/dev/null || fail "MessageDisplay hook did not return box-drawing output: $out"

  # Upstream termaid.py --claude-hook passes non-mermaid MessageDisplay JSON through in displayContent.
  out=$(CLAUDE_PLUGIN_ROOT="$root" CLAUDE_PROJECT_DIR="$repo" XDG_DATA_HOME="$xdg" CONVEYOR_TEST_SHM="$shm" TMPDIR="$tmp" \
    bash -c "$cmd" <<<"$plain_in" 2>"$err") \
    || fail "MessageDisplay hook failed on plain JSON: $out; stderr: $(cat "$err")"
  [ ! -s "$err" ] || fail "MessageDisplay hook wrote stderr on plain JSON: $(cat "$err")"
  jq -e '.hookSpecificOutput | .hookEventName == "MessageDisplay" and .displayContent == "hello world\n"' \
    <<<"$out" >/dev/null || fail "MessageDisplay hook did not pass plain delta through: $out"

  # Non-JSON stdin exits 0 with no output.
  out=$(bash "$root/hooks/termaid.sh" <<<"not json" 2>"$err") \
    || fail "termaid.sh failed on non-JSON input: $out; stderr: $(cat "$err")"
  [ -z "$out" ] && [ ! -s "$err" ] || fail "termaid.sh printed on non-JSON input: out='$out' err='$(cat "$err")'"

  # No python3 or python on PATH exits 0 with no output.
  nopy=$(without python3 python) || fail "without python3 python gave no PATH"
  out=$(PATH="$nopy" bash "$root/hooks/termaid.sh" <<<"$hook_in" 2>"$err") \
    || fail "termaid.sh failed with no python: $out; stderr: $(cat "$err")"
  [ -z "$out" ] && [ ! -s "$err" ] || fail "termaid.sh printed with no python: out='$out' err='$(cat "$err")'"

  # python3 older than 3.9 alone exits 0 with no output.
  mkdir -p "$b" || fail "stub dir was not made"
  printf '#!/usr/bin/env bash\nexit 1\n' > "$b/python3" && chmod +x "$b/python3" || fail "python3 stub was not made"
  out=$(PATH="$b:$nopy" bash "$root/hooks/termaid.sh" <<<"$hook_in" 2>"$err") \
    || fail "termaid.sh failed with old python3: $out; stderr: $(cat "$err")"
  [ -z "$out" ] && [ ! -s "$err" ] || fail "termaid.sh printed with old python3: out='$out' err='$(cat "$err")'"

  # python3 older than 3.9 falls through to python 3.9+.
  realpy=$(command -v python3) || fail "python3 not found for fallback test"
  ln -s "$realpy" "$b/python" || fail "python fallback link failed"
  out=$(PATH="$b:$nopy" bash "$root/hooks/termaid.sh" <<<"$hook_in" 2>"$err") \
    || fail "termaid.sh failed falling back to python: $out; stderr: $(cat "$err")"
  [ ! -s "$err" ] || fail "termaid.sh wrote stderr falling back to python: $(cat "$err")"
  jq -e '.hookSpecificOutput | .hookEventName == "MessageDisplay" and (.displayContent | test("┌.*─.*┐"))' \
    <<<"$out" >/dev/null || fail "termaid.sh did not render via python fallback: $out"
}

# Bug: bin/termaid is not executable, invokes the wrong launcher path or drops stdin/args, misses the python fallback,
# or fails to print 'termaid: needs Python 3.9 or later' and exit 127 when no Python 3.9+ is available.
t_termaidcmd() {
  local root=${SRC%/*} bin out rc err=$T/$CASE/err nopy b=$T/$CASE/pybin realpy
  local input='graph LR; A-->B'
  bin=$root/bin/termaid
  [ -x "$bin" ] || fail "bin/termaid is not executable"

  # Direct stdin renders Unicode box-drawing diagram with boxes A and B.
  out=$("$bin" <<<"$input" 2>"$err") \
    || fail "bin/termaid failed on stdin diagram: $out; stderr: $(cat "$err")"
  [ ! -s "$err" ] || fail "bin/termaid wrote stderr on stdin diagram: $(cat "$err")"
  grep -qE '┌─+┐.*┌─+┐' <<<"$out" && grep -qE '│[[:space:]]*A[[:space:]]*[│├].*[│┤][[:space:]]*B[[:space:]]*│' <<<"$out" \
    || fail "bin/termaid did not draw boxes A and B: $out"

  # Arguments pass through verbatim (--ascii selects ASCII borders).
  out=$("$bin" --ascii <<<"$input" 2>"$err") \
    || fail "bin/termaid --ascii failed: $out; stderr: $(cat "$err")"
  [ ! -s "$err" ] || fail "bin/termaid --ascii wrote stderr: $(cat "$err")"
  grep -qE '\+-+\+.*\+-+\+' <<<"$out" && grep -qE '\|[[:space:]]*A[[:space:]]*\|.*\|[[:space:]]*B[[:space:]]*\|' <<<"$out" \
    || fail "bin/termaid --ascii did not pass --ascii or draw boxes A and B: $out"

  # No python3 or python on PATH prints the exact error on stderr and exits 127.
  nopy=$(without python3 python) || fail "without python3 python gave no PATH"
  out=$(PATH="$nopy" "$bin" <<<"$input" 2>"$err"); rc=$?
  [ "$rc" = 127 ] || fail "bin/termaid exited $rc instead of 127 with no python: out='$out' err='$(cat "$err")'"
  [ -z "$out" ] || fail "bin/termaid printed stdout with no python: '$out'"
  [ "$(cat "$err")" = "termaid: needs Python 3.9 or later" ] \
    || fail "bin/termaid wrote unexpected stderr with no python: '$(cat "$err")'"

  # python3 older than 3.9 alone prints the exact error on stderr and exits 127.
  mkdir -p "$b" || fail "stub dir was not made"
  printf '#!/usr/bin/env bash\nexit 1\n' > "$b/python3" && chmod +x "$b/python3" || fail "python3 stub was not made"
  out=$(PATH="$b:$nopy" "$bin" <<<"$input" 2>"$err"); rc=$?
  [ "$rc" = 127 ] || fail "bin/termaid exited $rc instead of 127 with old python3: out='$out' err='$(cat "$err")'"
  [ -z "$out" ] || fail "bin/termaid printed stdout with old python3: '$out'"
  [ "$(cat "$err")" = "termaid: needs Python 3.9 or later" ] \
    || fail "bin/termaid wrote unexpected stderr with old python3: '$(cat "$err")'"

  # python3 older than 3.9 falls through to python 3.9+.
  realpy=$(command -v python3) || fail "python3 not found for fallback test"
  ln -s "$realpy" "$b/python" || fail "python fallback link failed"
  out=$(PATH="$b:$nopy" "$bin" <<<"$input" 2>"$err") \
    || fail "bin/termaid failed falling back to python: $out; stderr: $(cat "$err")"
  [ ! -s "$err" ] || fail "bin/termaid wrote stderr falling back to python: $(cat "$err")"
  grep -qE '│[[:space:]]*A[[:space:]]*[│├].*[│┤][[:space:]]*B[[:space:]]*│' <<<"$out" \
    || fail "bin/termaid did not draw boxes A and B via python fallback: $out"
}
