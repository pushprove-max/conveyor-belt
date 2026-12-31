#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
[ "${BASH_SOURCE[0]}" != "$0" ] || CONVEYOR_SHELL_TEST_CASE=${CONVEYOR_SHELL_TEST_CASE:-$(sed -n 's/^t_\([a-z0-9]*\)() {.*/\1/p' "$0" | tr '\n' ' ')} \
  CONVEYOR_SHELL_TEST_FILE=$0 exec bash "$(dirname "$0")/../conveyor.test.sh"

# <checkout>: the project's code that a profile is matched with, committed, and one file that git does not track.
pp_code() {
  mkdir -p "$1/src" || fail "no folder for the code"
  printf 'class Box:\n    def run(self):\n        return sum(range(9))\n\n\ndef main():\n    # one call\n    return Box().run()\n\n\nmain()\n' > "$1/src/work.py"
  printf 'function heavy() {\n  return 1;\n}\nheavy();\n' > "$1/src/app one.js"
  printf 'def one():\n    def says():\n        return 1\n    return says()\n\n\ndef two():\n    def says():\n        return 2\n    return says()\n' > "$1/src/twins.py"
  cp "$1/src/work.py" "$1/src/me@example.com.py"
  git -C "$1" add -A && git -C "$1" commit -qm 'the profiled code' || fail "the code could not be committed"
  echo 'x = 1' > "$1/src/new.py"
}
# <mode>: one check of helpers/perfprofile_check.py, in a process of its own.
pp_py() {
  local repo=$T/$CASE/repo
  mkdir -p "$repo" "$T/$CASE/profiles" && repo=$(cd "$repo" && pwd -P) && git -C "$repo" init -q || fail "no repository"
  git -C "$repo" config user.name t && git -C "$repo" config user.email t@example.com
  pp_code "$repo"
  PERFPROFILE_TOOLS=$SRC/tools PERFPROFILE_OUT=$T/$CASE/profiles \
    python3 "$SRC/tests/helpers/perfprofile_check.py" "$1" "$repo" "$(git -C "$repo" rev-parse HEAD)"
}

# Bug it catches: a schema v1 file keeps code that the commit does not track, or loses its own commit or total.
t_perfprofilejson() { pp_py json || fail "the JSON checks failed"; }

# Bug it catches: V8 time goes to the wrong sample, idle time counts as CPU, or a file URL does not match its file.
t_perfprofilev8() { pp_py v8 || fail "the V8 checks failed"; }

# Bug it catches: a stack's samples go to a caller, or to a leaf whose path or symbol the commit does not have.
t_perfprofilefolded() { pp_py folded || fail "the collapsed stack checks failed"; }

# Bug it catches: a file over the size, entry, stack or nesting limit is read, or one at the limit is refused.
t_perfprofilelimits() { pp_py limits || fail "the limit checks failed"; }

# Bug it catches: a negative, non-finite or mistyped measurement is accepted, or a pstats file is read by normalize().
t_perfprofilevalues() { pp_py values || fail "the measurement checks failed"; }

# Bug it catches: a private path, a user name or a raw field of the capture stays in the profile or in an error.
t_perfprofileprivacy() { pp_py privacy || fail "the privacy checks failed"; }

# Bug it catches: perf-export resolves its files outside the caller's folder, exports code that is not at HEAD, or writes
# a file that psprivate() refuses.
t_perfexport() {
  local at out=$T/$CASE/out.json err=$T/$CASE/err was
  setup '[]'
  pp_code "$R"
  at=$R/src
  (cd "$R" && python3 -m cProfile -o src/run.prof src/work.py) > /dev/null || fail "no pstats file"
  # The fixture's project is named main, as a function here is: its own name in the profile is no private data.
  (cd "$at" && loop perf-export run.prof ../out.json) > "$err" 2>&1 || fail "perf-export: $(cat "$err")"
  jq -e --arg sha "$(git -C "$R" rev-parse HEAD)" '.version == 1 and .commit == $sha and .source == "pstats" and .metric == "wall_us"
    and .total >= ([.entries[].self] | add) and all(.entries[]; .path == "src/work.py")
    and ([.entries[] | select(.symbol == "Box.run")] | length == 1 and .[0].calls == 1 and .[0].line == 2)' "$R/out.json" > /dev/null \
    || fail "wrong export: $(cat "$R/out.json")"
  # Bug: CPU seconds of another timer are called wall time, and nothing tells the user.
  grep -qF "wrong if the profile did not use cProfile's default timer" "$err" || fail "perf-export did not name the timer it assumes: $(cat "$err")"
  ! grep -qF "$R" "$R/out.json" || fail "the export holds the checkout's path"
  mv "$R/out.json" "$out" && was=$(cat "$out")

  echo '# edited' >> "$at/work.py"
  ! (cd "$R" && loop perf-export src/run.prof "$out") > "$err" 2>&1 && grep -qF '1 profiled file(s) differ from commit' "$err" \
    || fail "perf-export src/run.prof labelled edited code with HEAD: $(cat "$err")"
  # Bug: the error prints a path of the capture, which psprivate() has not checked yet.
  ! grep -qF 'work.py' "$err" || fail "perf-export src/run.prof printed a captured path: $(cat "$err")"
  git -C "$R" checkout -q -- src/work.py

  # A tracked path that holds a handle passes the tracked-file match and the tool's own check: only psprivate() refuses it.
  cp "$at/work.py" "$at/@someone.py"
  git -C "$R" add src/@someone.py && git -C "$R" commit -qm 'a private path' || fail "commit failed"
  (cd "$R" && python3 -m cProfile -o src/run.prof src/@someone.py) > /dev/null || fail "no second pstats file"
  ! (cd "$R" && loop perf-export src/run.prof "$out") > "$err" 2>&1 && grep -qF 'names a person, an email' "$err" \
    || fail "perf-export src/run.prof kept a private path: $(cat "$err")"
  [ "$(cat "$out")" = "$was" ] || fail "a refused export changed the output file"
}
