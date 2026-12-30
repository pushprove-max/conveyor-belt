# SPDX-License-Identifier: Apache-2.0
# The test map (docs/configuration.md, The test map): which test files cover which source files, so a card's run is
# given the tests that cover what its change touches (testsel(), lib/testrun.sh). Setup makes it (setup()), with the
# project's own coverage tool; a whole run on main refreshes it from its own coverage when it is due (mapcovon(),
# maprefresh()); a card's run never makes or adds to it.
# The made map is the file test-map.json in the pack folder (mappath()): {commit (the commit it was made on), built (the
# commit of its last whole build, mapdue()'s age), command (the pack's test.command then), language, made (when),
# seconds (how long the run took), updated (after an update, mapbuild() update: {at, seconds, ran}: when, how long, how
# many test files it ran again), tests (the test files mapped), sources: {<source file>: [<test file>, ...]},
# notMapped: [{file, why}] (the test files its run could not map: each failed under it, or runs only under another runner, mapcollect(); none pick a card's tests)}.
# The pack's test.map: unset, the made map; "off", no map (a card's tests are found by name); else a path from the
# repository root of a map the project keeps itself, read in the card's worktree and never made or refreshed here
# (mapread()).
mappath() { echo "${PACK%/*}/test-map.json"; }
# The run that makes the map, while it runs (setup's, mapbuild(); a refresh, mapcovon() to maprefresh()), says how far
# it is in test-map.run.json beside the map (mapprogpath()): {pid, started, done, of}: the engine process it runs in,
# when it started (seconds since 1970), and how many of its test files have run, of how many. A run that makes the map
# removes the file; one that fails leaves {failed: <why>} (mapend()). Pulse reads it (mapstate()). MAPRUN, set by the
# caller, turns it on in mapcollect().
mapprogpath() { echo "${PACK%/*}/test-map.run.json"; }
# The file written, whole, from jq's output with <jq arguments>; with none (or jq failing), left as it was. The file
# beside it is named by the writing process (the count of a refresh writes it too, mapcovon()).
mapput() { # <jq arguments>...
  local f t; f=$(mapprogpath); t=$f.$BASHPID
  jq -c "$@" > "$t" 2>/dev/null && mv -f "$t" "$f" || { rm -f "$t"; return 1; }
}
# A run's progress that cannot be written never fails the run. Its pid is the engine process's ($$), or MAPPID: a
# build by hand runs in a subshell of a process that has ended by then (maprunbuild()).
mapstart() { mapput -n --argjson p "${MAPPID:-$$}" --argjson of "$1" '{pid: $p, started: (now | floor), done: 0, of: $of}' || :; } # <of>
mapstep() { mapput -e --argjson d "$1" 'select(.pid) | .done = $d' "$(mapprogpath)" || :; } # <done>: only while the file is a run's
# Why a run failed, in one line: the first of its <stderr file> (mapfail()'s, without the output it introduces); exit 1
# with none.
mapwhy() { head -n 1 "$1" 2>/dev/null | sed 's/; the end of its output:$//' | grep .; }
mapend() { if [ $# = 0 ]; then rm -f "$(mapprogpath)"; else mapput -n --arg w "$1" '{failed: $w}'; fi; } # [<why it failed>]
# The test map's state, as Pulse shows it (`conveyor.sh testmap`, hooks/units-fetch.sh), one JSON object:
# {state: "running", done, of, started} while a run makes it (test-map.run.json, its process alive); {state: "failed",
# why} after a run that failed, or whose process ended before it said how (killed), or for a map mapread() cannot
# read; {state: "off"} with test.map off (a failed run before it is no matter); {state: "none"} with no made map; else {state: "made", sources, tests, age}:
# how many source and test files it maps, and how many commits it is behind <dir>'s HEAD (mapread(); null for a map of
# the project's own). A pack that cannot be read gives none (exit 1).
mapstate() { # <dir>
  local p pid m out
  p=$(jq -ce 'objects' "$(mapprogpath)" 2>/dev/null) && pid=$(jq -r '.pid | numbers' <<<"$p")
  if [ -n "${pid:-}" ] && kill -0 "$pid" 2>/dev/null; then jq -c '{state: "running", done, of, started}' <<<"$p"; return 0; fi
  packget test.map m 2>/dev/null || return 1
  [ "$m" != off ] || { echo '{"state":"off"}'; return 0; }
  if [ -n "$p" ]; then
    if [ -n "${pid:-}" ]; then echo '{"state":"failed","why":"its run stopped before it ended"}'
    else jq -c '{state: "failed", why: (.failed | strings // "")}' <<<"$p"; fi
    return 0
  fi
  out=$(mapread "$1") || { jq -nc --arg w "$out" '{state: "failed", why: $w}'; return 0; }
  [ -n "$out" ] || { echo '{"state":"none"}'; return 0; }
  jq -c '{state: "made", sources: (.sources | length), tests: ([.sources[][]] | unique | length), age}' <<<"$out"
}
# The language whose coverage tool makes the map, from the files at the root of <dir>: go, rust, ruby, node or python;
# nothing for another.
maplang() { # <dir>
  if [ -e "$1/go.mod" ]; then echo go
  elif [ -e "$1/Cargo.toml" ]; then echo rust
  elif [ -e "$1/Gemfile" ] || [ -e "$1/.rspec" ]; then echo ruby
  elif [ -e "$1/package.json" ]; then echo node
  elif [ -e "$1/pyproject.toml" ] || [ -e "$1/setup.py" ] || [ -e "$1/setup.cfg" ] || [ -e "$1/pytest.ini" ] || [ -e "$1/tox.ini" ]; then echo python
  fi
}
# The coverage tool of <language>, and whether it is there: prints its name, or why there is none (exit 1). Node: V8's
# own coverage (NODE_V8_COVERAGE), a test file at a time; Python: coverage.py, with dynamic contexts (a test function
# each); Go: a coverage profile of each package's tests; Rust: cargo llvm-cov, a test binary at a time; Ruby: SimpleCov,
# a spec file at a time.
maptool() { # <language> <dir>
  case $1 in
    node) command -v node >/dev/null && echo 'V8 coverage' || { echo 'node is not installed'; return 1; } ;;
    python) command -v coverage >/dev/null && echo 'coverage.py' || { echo 'coverage.py (the coverage command) is not installed'; return 1; } ;;
    go) command -v go >/dev/null && echo 'go test -coverprofile' || { echo 'go is not installed'; return 1; } ;;
    rust) if [ -n "${CONVEYOR_NO_REPO_EXEC:-}" ]; then (cd / && cargo llvm-cov --version) >/dev/null 2>&1; else cargo llvm-cov --version >/dev/null 2>&1; fi \
      && echo 'cargo llvm-cov' || { echo 'cargo-llvm-cov is not installed'; return 1; } ;;
    ruby) if [ -n "${CONVEYOR_NO_REPO_EXEC:-}" ] && [ -e "$2/Gemfile" ]; then
        echo 'SimpleCov is not checked before setup (Gemfile present)'; return 1
      elif [ -n "${CONVEYOR_NO_REPO_EXEC:-}" ]; then
        (cd / && ruby -e 'require "simplecov"') >/dev/null 2>&1 \
          && echo SimpleCov || { echo 'SimpleCov is not installed'; return 1; }
      else
        (cd "$2" && if [ -e Gemfile ]; then bundle exec ruby -e 'require "simplecov"'; else ruby -e 'require "simplecov"'; fi) >/dev/null 2>&1 \
          && echo SimpleCov || { echo 'SimpleCov is not installed'; return 1; }
      fi ;;
    *) echo 'its language has no coverage tool the test map knows (Node, Python, Go, Rust or Ruby)'; return 1 ;;
  esac
}
# The tracked test files (testpaths(), the pack's tests.patterns) of <language> in <dir>, one a line: Node's are all of
# those that are .js, .mjs, .cjs, .ts and the like (src/test-a.mjs, checks/one.js), as node --test runs any file it is
# given; Python's test_*.py and *_test.py; Go's *_test.go; Rust's test binaries, tests/*.rs; Ruby's *_spec.rb. Of the
# others, a file a test reads (a helper under test/) is no test of its own.
maptests() { # <dir> <language>
  local rx
  case $2 in
    node) rx='\.[cm]?[jt]sx?$' ;; python) rx='(^|/)(test_[^/]*|[^/]*_test)\.py$' ;;
    go) rx='_test\.go$' ;; rust) rx='^tests/[^/]+\.rs$' ;; ruby) rx='_spec\.rb$' ;; *) return 0 ;;
  esac
  git -C "$1" -c core.quotePath=false ls-files 2>/dev/null | testpaths | grep -E "$rx" || :
}
# The command that runs one test file (Node, Ruby), from the pack: test.fileCommand, the path added at its end and in
# CONVEYOR_TEST_FILE; else test.command with the path given as test.list says (listcmd(), lib/cardlist.sh); else the
# language's own runner: node --test, or rspec (through bundle exec with a Gemfile).
mapone() { # <dir> <test file> <language>
  local fc cmd lm q
  q=$(printf %q "$2"); packget test.fileCommand fc test.command cmd test.list lm || return 1
  if [ -n "$fc" ]; then echo "export CONVEYOR_TEST_FILE=$q; $fc $q"
  elif [ "$lm" = args ] && [[ $(testrunner "$cmd" "$1") != named* ]]; then echo "$cmd $q"
  elif [ "$lm" = placeholder ] && [[ $cmd == *'{files}'* ]]; then echo "${cmd//\{files\}/"$q"}"
  elif [ "$lm" = env ]; then echo "export CONVEYOR_TEST_FILES=$q; $cmd"
  elif [ "$3" = ruby ]; then if [ -e "$1/Gemfile" ]; then echo "bundle exec rspec $q"; else echo "rspec $q"; fi
  else echo "node --test $q"; fi
}
# Runs every test file of the language (maptests()) in <dir>, or those of <file> (an update, mapbuild()), under the
# language's coverage tool (Python: the test command's whole suite, its pairs read for those files alone, mappy()) and
# prints what each touched, one `<test file><TAB><file>` a line (a path from the root of <dir>, any file: mapwrite()
# keeps the tracked source files). A test file (Go: a package's) whose run fails is not mapped, and the others go on:
# it is written to <tmp>/skipped, a line {file, why} each (why: the end of its output, mapskip()). So is a Node test
# file whose imports show it runs only under another runner (mapother()), before it runs. It fails (its output's last
# lines to stderr) when the tool fails, a Python suite fails other than by its tests (a test file whose test failed is
# not mapped, as above), or no test file ran. The run's output is in <tmp>/log.
# Each test file's (Go: package's) coverage is removed once its pairs are read (#1348): kept to the end of a suite of
# 1500 files, it can fill a /tmp that has a quota, and a <tmp>/skipped cut short there cannot be saved.
# With MAPRUN set, it says how far it is (mapstart(), mapstep()): a file at a time for Node, Ruby and Rust, a package's
# files at a time for Go; for Python, as the run's output names its test files (mappyran()), looked at every 2 seconds
# while the suite runs.
mapfail() { echo "$1 failed under coverage; the end of its output:" >&2; tail -n 20 "$2/log" >&2; return 1; } # <what> <tmp folder>
# <test files> not mapped, with <why> (or, with none, the end of <tmp>/out: the output of the run that failed), each a
# line of <tmp>/skipped.
mapskip() { # <tmp folder> <why or ""> <test file>...
  local tmp=$1 w=$2; shift 2
  [ -n "$w" ] || w="failed under coverage; the end of its output:"$'\n'"$(tail -n 10 "$tmp/out" 2>/dev/null | cut -c 1-300)"
  [ $# = 0 ] || printf '%s\n' "$@" | jq -Rc --arg w "$w" 'select(. != "") | {file: ., why: $w}' >> "$tmp/skipped"
}
# Why a Node <test file> in <dir> runs only under another runner, from its imports (exit 1 when it does not):
# claude-code/testing, the test API of Claude Code's mod test runner, which node --test does not have.
mapother() { # <dir> <test file>
  grep -qE "(from|import|require\\()[[:space:]]*['\"]claude-code/testing['\"]" "$1/$2" 2>/dev/null || return 1
  echo "it imports claude-code/testing, so it runs only under Claude Code's mod test runner"
}
# GOPKGDIR: the jq definition gopkgdir, the package folder of a Go file's path: the path without its last part, "." for
# a file at the root. mapcollect() runs each such folder once, and mapredo() (lib/testmaphand.sh) runs again each
# test file of one.
GOPKGDIR='def gopkgdir: if test("/") then sub("/[^/]*$"; "") else "." end; '
mapcollect() { # <dir> <language> <tmp folder> [<file of the test files to run, one a line>]
  local d=$1 lang=$2 tmp=$3 abs t n=0 k=0 ok=0 rc cmd m ts mod rx w fl=()
  if [ -n "${4:-}" ]; then mapfile -t ts < <(grep . "$4"); else mapfile -t ts < <(maptests "$d" "$lang"); fi
  [ ${#ts[@]} -gt 0 ] || { echo "no $lang test files are ${4:+listed to run in }${4:-tracked}" >&2; return 1; }
  : > "$tmp/skipped" && : > "$tmp/unrun" || return 1 # unrun: each test file left out before its run started
  [ -z "${MAPRUN:-}" ] || mapstart ${#ts[@]}
  abs=$(cd "$d" && pwd -P) || return 1
  local -a run=(timeout --kill-after=30 "${TEST_TIMEOUT:-3600}" bash -c)
  case $lang in
    node|ruby)
      if [ "$lang" = ruby ]; then
        printf '%s\n' 'require "simplecov"' 'SimpleCov.coverage_dir(ENV.fetch("CONVEYOR_MAP_COV"))' \
          'SimpleCov.formatter = SimpleCov::Formatter::SimpleFormatter' 'SimpleCov.start' > "$tmp/cov.rb" || return 1
      fi
      for t in "${ts[@]}"; do
        n=$((n + 1)); mkdir -p "$tmp/c$n" && cmd=$(mapone "$d" "$t" "$lang") || return 1
        if [ "$lang" = node ] && w=$(mapother "$d" "$t"); then mapskip "$tmp" "$w" "$t"; printf '%s\n' "$t" >> "$tmp/unrun"
        elif [ "$lang" = node ]; then
          if (cd "$d" && NODE_V8_COVERAGE=$tmp/c$n "${run[@]}" "$cmd") > "$tmp/out" 2>&1 < /dev/null; then ok=$((ok + 1))
            cat "$tmp/c$n"/*.json 2>/dev/null | jq -r --arg r "file://$abs/" --arg t "$t" '.result[]?.url | strings | select(startswith($r)) | ltrimstr($r) | "\($t)\t\(.)"'
          else mapskip "$tmp" '' "$t"; fi
        elif (cd "$d" && CONVEYOR_MAP_COV=$tmp/c$n RUBYOPT="-r$tmp/cov.rb ${RUBYOPT:-}" "${run[@]}" "$cmd") > "$tmp/out" 2>&1 < /dev/null \
          && jq -r --arg r "$abs/" --arg t "$t" '.[]?.coverage | objects | to_entries[]
            | select(.value | (if type == "object" then .lines else . end) | arrays | any(type == "number" and . > 0))
            | .key | select(startswith($r)) | ltrimstr($r) | "\($t)\t\(.)"' "$tmp/c$n/.resultset.json" 2>> "$tmp/out"; then ok=$((ok + 1))
        else mapskip "$tmp" '' "$t"; fi
        cat "$tmp/out" >> "$tmp/log" 2>/dev/null; rm -rf "$tmp/out" "$tmp/c$n"
        [ -z "${MAPRUN:-}" ] || mapstep $n
      done ;;
    python)
      # The module and arguments of the test command (python -m <module> ..., pytest ...), else pytest.
      packget test.command cmd || return 1
      if [[ $cmd =~ ^(python3?|py)[[:space:]]+-m[[:space:]]+(.+)$ ]]; then m="-m ${BASH_REMATCH[2]}"
      elif [[ $cmd =~ ^pytest([[:space:]].*)?$ ]]; then m="-m pytest${BASH_REMATCH[1]}"; else m='-m pytest'; fi
      # Its output names each test file (mappyran()) even where the command is quiet (pytest -q prints only dots,
      # unittest without -v too): the last verbosity given wins.
      if [ -n "${MAPRUN:-}" ]; then case $m in '-m pytest'|'-m pytest '*) m+=' --verbosity=0' ;; '-m unittest'|'-m unittest '*) m+=' -v' ;; esac; fi
      printf '[run]\ndynamic_context = test_function\nrelative_files = True\n' > "$tmp/rc" && printf '%s\n' "${ts[@]}" > "$tmp/tests" || return 1
      # The whole suite runs, so a failure line names any of its test files (<tmp>/all), not only those to run.
      if [ -n "${4:-}" ]; then maptests "$d" "$lang" > "$tmp/all" || return 1; else cp "$tmp/tests" "$tmp/all" || return 1; fi
      if [ -n "${MAPRUN:-}" ]; then
        while :; do mapstep "$(mappyran "$tmp/tests" "$tmp/log" | wc -l)"; sleep 2; done > /dev/null 2>&1 < /dev/null 8>&- &
        k=$!
      fi
      (cd "$d" && COVERAGE_FILE=$tmp/py.cov "${run[@]}" "coverage run --rcfile=$(printf %q "$tmp/rc") $m") >> "$tmp/log" 2>&1 < /dev/null; rc=$?
      [ "$k" = 0 ] || { kill "$k" 2>/dev/null; wait "$k" 2>/dev/null; rm -f "$(mapprogpath).$k"; } # and its count's file, if killed as it wrote
      # A suite whose tests failed (exit 1, pytest's and unittest's) leaves out the files its failure lines name
      # (pytest's FAILED and ERROR: mappyfailed(); unittest's FAIL: and ERROR: mappyut()), not mapped, and maps the others; any other failure,
      # or a failed run that names none, fails the build.
      w=''; [ $rc != 1 ] || w=$({ mappyfailed "$tmp/all" "$tmp/log"; mappyut "$tmp/all" "$tmp/log"; } | sort -u)
      [ $rc = 0 ] || [ -n "$w" ] || { mapfail 'the suite' "$tmp"; return 1; }
      w=$(grep -xF -f "$tmp/tests" <<<"$w") # of those, the files it maps: a failed file not to run again stays as the map has it
      [ -z "$w" ] || { mapfile -t fl <<<"$w"; mapskip "$tmp" 'a test of it failed under coverage' "${fl[@]}"; }
      (cd "$d" && COVERAGE_FILE=$tmp/py.cov coverage json --rcfile="$tmp/rc" --show-contexts -o "$tmp/py.json") >> "$tmp/log" 2>&1 < /dev/null || { mapfail 'coverage json' "$tmp"; return 1; }
      [ -z "${MAPRUN:-}" ] || mapstep ${#ts[@]}
      [ "${#fl[@]}" -ge ${#ts[@]} ] || ok=1
      mappy "$abs" "$tmp/py.json" "${ts[@]}" | awk -F'\t' 'NR == FNR { x[$0]; next } !($1 in x)' <(printf '%s\n' "${fl[@]}") - ;;
    go)
      mod=$(cd "$d" && go list -m 2>>"$tmp/log") || { mapfail 'go list -m' "$tmp"; return 1; }
      # Each package that holds a test file, once: its profile is of its test files together.
      while IFS= read -r m; do
        n=$((n + 1)); rx=$([ "$m" = . ] && echo '^[^/]+$' || printf '^%s/[^/]+$' "$m")
        if (cd "$d" && "${run[@]}" "go test -count=1 -coverpkg=./... -coverprofile=$(printf %q "$tmp/go$n") ./$(printf %q "$m")") > "$tmp/out" 2>&1 < /dev/null; then ok=$((ok + 1))
          awk -v m="$mod/" 'NR > 1 && $NF > 0 { f = $1; sub(/:[^:]*$/, "", f); if (index(f, m) == 1) print substr(f, length(m) + 1) }' "$tmp/go$n" | sort -u \
            | while IFS= read -r f; do printf '%s\n' "${ts[@]}" | grep -E "$rx" | while IFS= read -r t; do printf '%s\t%s\n' "$t" "$f"; done; done
        else mapfile -t w < <(printf '%s\n' "${ts[@]}" | grep -E "$rx"); mapskip "$tmp" '' "${w[@]}"; fi
        cat "$tmp/out" >> "$tmp/log" 2>/dev/null; rm -f "$tmp/out" "$tmp/go$n"
        [ -z "${MAPRUN:-}" ] || { k=$((k + $(printf '%s\n' "${ts[@]}" | grep -cE "$rx"))); mapstep $k; }
      done < <(printf '%s\n' "${ts[@]}" | jq -Rr "$GOPKGDIR"'gopkgdir' | sort -u) ;;
    rust)
      for t in "${ts[@]}"; do
        n=$((n + 1)); m=${t##*/}; m=${m%.rs}
        if (cd "$d" && "${run[@]}" "cargo llvm-cov --json --summary-only --test $(printf %q "$m") > $(printf %q "$tmp/rs$n.json")") > "$tmp/out" 2>&1 < /dev/null; then ok=$((ok + 1))
          jq -r --arg r "$abs/" --arg t "$t" '.data[]?.files[]? | select(.summary.lines.covered > 0) | .filename | select(startswith($r)) | ltrimstr($r) | "\($t)\t\(.)"' "$tmp/rs$n.json"
        else mapskip "$tmp" '' "$t"; fi
        cat "$tmp/out" >> "$tmp/log" 2>/dev/null; rm -f "$tmp/out" "$tmp/rs$n.json"
        [ -z "${MAPRUN:-}" ] || mapstep $n
      done ;;
    *) echo "no coverage tool for $lang" >&2; return 1 ;;
  esac
  # No test file ran: the run fails, saying so, with the first that could not be mapped.
  [ "$ok" = 0 ] || return 0
  jq -r 'select(.file) | "no test file could be mapped (each failed under coverage or runs only under another runner); the first, \(.file): \(.why)"' "$tmp/skipped" 2>/dev/null \
    | head -n 12 | grep . >&2 || echo "no test file could be mapped" >&2
  return 1
}
# The pairs (mapcollect()'s lines) of coverage.py's report <json> (coverage json --show-contexts) of a run in <dir>: a
# context is a test function's dotted name (<module>.<class>.<function>), and its test file is the one of <tests> whose
# path, as a module name, is the longest that starts it (tests/test_a.py: tests.test_a, or test_a as pytest may import it).
mappy() { # <dir, absolute> <json> <test file>...
  local r=$1/ j=$2; shift 2
  jq -rn --arg r "$r" --slurpfile j "$j" --rawfile ts <(printf '%s\n' "$@") '[$ts | split("\n")[] | select(. != "")] as $ts
    | [$ts[] | . as $t | sub("\\.py$"; "") | split("/") as $p | range($p | length) | {t: $t, m: ($p[.:] | join("."))}] as $ms
    | $j[0].files | to_entries[] | .key as $f | ($f | ltrimstr($r)) as $f
    | [.value.contexts // {} | .[][]] | unique[] | select(. != "") as $c
    | [$ms[] | select(.m as $m | $c | startswith($m + "."))] | max_by(.m | length) // empty | "\(.t)\t\($f)"'
}
# The pairs of V8's coverage files in <folder> (NODE_V8_COVERAGE) of a run in <dir>: a file is a Node process, and
# each test file of <tests> it ran goes with every file of <dir> it ran (node --test runs each test file in a process
# of its own; a runner that runs them all in one process maps each of its sources to all of them).
mapv8() { # <dir, absolute> <folder> <test file>...
  local r=$1/ c=$2 fs=(); shift 2
  fs=("$c"/*.json); [ -e "${fs[0]}" ] || return 0
  # The coverage files and the tests go through standard input and a file, not as arguments: both grow with the project.
  printf '%s\0' "${fs[@]}" | xargs -0 cat | jq -rn --arg r "file://$r" --rawfile ts <(printf '%s\n' "$@") '([$ts | split("\n")[] | select(. != "")] | INDEX(.)) as $ts
    | inputs | [.result[]?.url | strings | select(startswith($r)) | ltrimstr($r)] | unique
    | . as $fs | .[] | select($ts[.]) as $t | $fs[] | "\($t)\t\(.)"'
}
# Writes the map of <dir> from <pairs> (mapcollect()'s lines): of each test, the tracked files it touched that are not
# test files are its sources: a new map, of every test the run mapped, on <dir>'s HEAD. <not mapped> (mapcollect()'s
# <tmp>/skipped, or "" for none) is its notMapped, which also names each test runner (TESTRUNNERS, no test file:
# testpaths()) with the reason RUNNERFIX. Written beside it and moved in, so a reader never sees half. Its commit is
# <commit>, the one the run started on (mapbuild()), else HEAD: main can move on while the run goes, and a later commit
# would mark changes covered that the run did not see.
# An update (given <run> and <gone>, mapredo()'s files) starts from the map there: each file of both leaves tests, every
# sources list (a source of <gone> its key too) and notMapped, and the pairs and not mapped files of <run> come in; it
# keeps built (the old commit when it has none) and seconds, and sets updated: {at, seconds, ran (the files of <run>
# but those of <unrun>, mapcollect()'s files left out before their run started)}.
mapwrite() { # <dir> <pairs file> <not mapped file, or ""> <language> <seconds> [<commit> [<run file> <gone file> <unrun file>]]
  local d=$1 p=$2 nm=${3:-/dev/null} lang=$4 sec=$5 sha=${6:-} f cmd
  f=$(mappath); packget test.command cmd && { [ -n "$sha" ] || sha=$(git -C "$d" rev-parse HEAD); } || return 1
  names || return 1
  jq -n --arg rn "$TESTRUNNERS" --arg rf "$RUNNERFIX" --rawfile p "$p" --rawfile all <(git -C "$d" -c core.quotePath=false ls-files) --rawfile ts <(git -C "$d" -c core.quotePath=false ls-files | testpaths) \
    --arg sha "$sha" --arg cmd "$cmd" --arg l "$lang" --argjson s "$sec" --slurpfile nm "$nm" --arg up "${7:+1}" \
    --rawfile rd "${7:-/dev/null}" --rawfile gn "${8:-/dev/null}" --rawfile un "${9:-/dev/null}" --slurpfile old <(if [ -n "${7:-}" ]; then cat "$f"; fi) '
    def ls: split("\n") | map(select(. != ""));
    (($all | ls) - ($ts | ls) | INDEX(.)) as $src
    | [$p | ls[] | split("\t") | select(length == 2 and $src[.[1]])] as $pairs
    | ([$nm[] | objects] + [$rn | ls[] | {file: ., why: $rf}]) as $nms
    | if $up == "" then {commit: $sha, built: $sha, command: $cmd, language: $l, made: (now | todate), seconds: $s, tests: ([$pairs[][0]] | unique), sources: {}}
        | .notMapped = ($nms | unique_by(.file))
      else ($rd | ls) as $rd | ($rd + ($gn | ls) | INDEX(.)) as $x | $old[0]
        | .built = (.built // .commit) | .commit = $sha | .made = (now | todate) | .updated = {at: (now | todate), seconds: $s, ran: ($rd - ($un | ls) | length)}
        | .tests = ([.tests[]? | select($x[.] | not)] + [$pairs[][0]] | unique)
        | .sources = (.sources // {} | with_entries(select($x[.key] | not) | .value |= map(select($x[.] | not)) | select(.value | length > 0)))
        | .notMapped = ([.notMapped[]? | select($x[.file] | not)] + $nms | unique_by(.file)) end
    | reduce $pairs[] as $x (.; .sources[$x[1]] = ((.sources[$x[1]] // []) + [$x[0]] | unique))' > "$f.new" && mv -f "$f.new" "$f" || { rm -f "$f.new"; return 1; }
}
# What the run that makes the map may cost, as setup asks before it: the time of the last whole-suite run recorded
# (its files' seconds added up: suiterec(), lib/testlist.sh), or that none is recorded. The run is the one SPTIMED
# (lib/testfiles.sh) takes, suitelast (jq/suitelast.jq): the newest line with a number in wall, as a run of chosen
# files, a run by hand or a line written by hand has none; testmap.py suitesec() is its twin.
mapsuitesec() {
  local d
  d=$(<"${BASH_SOURCE[0]%/*}/../jq/suitelast.jq") || return 1
  jq -rs "$d"'
    suitelast | select(.files | type == "object") | [.files[].sec | numbers] | add // empty | round' "${STATE%/*}/suiteruns.jsonl" 2>/dev/null
}
mapcost() {
  local s
  s=$(mapsuitesec)
  if [ -n "$s" ]; then echo "It takes about ${s}s or more: the last whole-suite run took ${s}s."
  else echo "Its time is not known (no whole-suite run is recorded): about as long as the whole suite, or more."; fi
}
# Makes the map of <dir> (setup's main checkout) with the whole suite under coverage
# (mapcollect()), and says how many sources and tests it mapped, how many test files it could not map, and how long
# the run took; exit 1, saying why, when the language has no tool, or the run fails (the tool fails, or no test file
# maps), or the map cannot be saved (mapwrite()): the map there is kept, and with none a card's tests are found by name.
# The run says how far it is as it goes, and why it failed when it does, in test-map.run.json (mapprogpath()): the
# first line of the save's own error when the save failed, else of the run's. A run that fails keeps its files (pairs,
# skipped, err: the run's stderr, save.err: the save's, log: the run's output) in test-map.failed in the state folder
# (mapkeptpath()) until the next build starts, as its temporary folder is removed.
# With update (`testmap update`, mapask()), it runs again only the test files whose coverage can have changed since the
# map's commit (mapredo()) and writes them into the map there (mapwrite()); it refuses (exit 1, saying why) a map that
# must be built whole (mapwhole()). With none to run again it runs nothing and writes the map with ran 0.
mapkeptpath() { echo "${STATE%/*}/test-map.failed"; }
mapbuild() { # <dir> [update]
  testconfigured testmap || return $?
  local lang tool tmp at=$SECONDS rc=0 sec why e k f sha MAPRUN=1 kept=1 up=() no='no test map' by="; a card's tests are found by name"
  [ "${2:-}" != update ] || { no='the test map is not updated, and the map there is kept'; by=''; }
  lang=$(maplang "$1"); tool=$(maptool "$lang" "$1") || { echo "conveyor: $no: $tool$by" >&2; return 1; }
  [ "${2:-}" != update ] || ! why=$(mapwhole "$1") || { echo "conveyor: $no: it must be built whole (testmap build), as $why" >&2; return 1; }
  # The commit the map is written on is the one the run starts on (mapwrite()): main can move on while it runs.
  sha=$(git -C "$1" rev-parse HEAD) || { echo "conveyor: $no: the head of $1 cannot be read$by" >&2; return 1; }
  tmp=$(mktemp -d) || return 1
  k=$(mapkeptpath); rm -rf "$k"
  # An update runs only the test files mapredo() gives, and with none runs nothing: its pairs, skipped and unrun are empty.
  if [ "${2:-}" = update ]; then up=("$tmp/run" "$tmp/gone" "$tmp/unrun"); : > "$tmp/pairs"; : > "$tmp/skipped"; : > "$tmp/unrun"; mapredo "$1" "$tmp" "$sha" 2> "$tmp/err" || rc=1; fi
  [ $rc != 0 ] || { [ ${#up[@]} != 0 ] && [ ! -s "$tmp/run" ]; } || mapcollect "$1" "$lang" "$tmp" "${up[@]:0:1}" > "$tmp/pairs" 2> "$tmp/err" || rc=1
  # An update's run read <dir>'s files as they were while it ran: a commit landed since its start (a test file that
  # imports another source) gave it coverage of no commit it writes. Its files are run again from the map's commit at
  # the next update, as the map there is kept; with no run, nothing was read.
  [ $rc != 0 ] || [ ${#up[@]} = 0 ] || [ ! -s "$tmp/run" ] || [ "$(git -C "$1" rev-parse HEAD 2>/dev/null)" = "$sha" ] \
    || { echo "main moved on from $sha while its test files ran, so the coverage read may be of a later commit" > "$tmp/err"; rc=1; }
  [ $rc != 0 ] || [ ${#up[@]} != 0 ] || [ -s "$tmp/pairs" ] || { echo 'it mapped no test file' > "$tmp/err"; rc=1; }
  sec=$((SECONDS - at))
  if [ $rc = 0 ] && mapwrite "$1" "$tmp/pairs" "$tmp/skipped" "$lang" "$sec" "$sha" "${up[@]}" 2> "$tmp/save.err"; then
    mapend
    if [ ${#up[@]} != 0 ]; then jq -r --arg tool "$tool" --arg f "$(mappath)" '"conveyor: updated the test map \($f) with \($tool): ran \(.updated.ran) test files again, in \(.updated.seconds)s; "
      + "it maps \(.sources | length) source files, \(.tests | length) test files"' "$(mappath)"
    else jq -r --arg tool "$tool" --arg f "$(mappath)" '"conveyor: wrote the test map \($f) with \($tool): \(.sources | length) source files, \(.tests | length) test files\(.notMapped | length
      | if . > 0 then ", \(.) not mapped (each with why in its notMapped)" else "" end), in \(.seconds)s"' "$(mappath)"; fi
  else
    # why: the reason's one line; e: the whole error, as the output gives it.
    if [ $rc = 0 ]; then
      why="the map could not be written$(mapwhy "$tmp/save.err" | sed 's/^/: /')"
      e=$(cat "$tmp/save.err" 2>/dev/null); e="the map could not be written${e:+: $e}"
    else
      why=$(mapwhy "$tmp/err" || echo 'it stopped with no error message')
      e=$(cat "$tmp/err" 2>/dev/null); e=${e:-$why}
    fi
    # A file that could not be moved stays in $tmp, which is then kept, not removed, and the reason names it.
    mkdir -p "$k" || kept=''
    for f in pairs skipped err save.err log; do [ -z "$kept" ] || [ ! -e "$tmp/$f" ] || mv -f "$tmp/$f" "$k/" || kept=''; done
    [ -n "$kept" ] || why="$why; its files could not all be kept in $k; those not moved are left in $tmp"
    mapend "the run with $tool failed after ${sec}s: $why"
    echo "conveyor: $no: the run with $tool failed after ${sec}s$by: $e" >&2
    if [ -n "$kept" ]; then echo "conveyor: the failed run's files are kept in $k" >&2
    else echo "conveyor: the failed run's files could not all be kept in $k; those not moved are left in $tmp" >&2; fi
    rc=1
  fi
  [ -z "$kept" ] || rm -rf "$tmp"; return $rc
}
# A build or an update by hand (`conveyor.sh testmap build` or `update`, the Board's Build and Update the test map): mapbuild() on
# the main checkout, in the background, on one of the machine's test slots as a test run takes one (tests(),
# lib/testrun.sh). Its record is test-map.build.json beside the map (mapbuildpath()): {pid (its runner, while it runs),
# start, end (seconds since 1970; end null while it runs), state (waiting for a test slot, running, made, failed or
# stopped), reason (failed or stopped: why), tool (the coverage tool), kind (build or update)}. One build at a time
# (an update is one too): the runner holds an flock on test-map.lock
# (maplockpath()) from the ask to its end, and a whole run on main does not collect coverage meanwhile (mapcovon()).
mapbuildpath() { echo "${PACK%/*}/test-map.build.json"; }
maplockpath() { echo "${PACK%/*}/test-map.lock"; }
mapheld() { [ -e "$(maplockpath)" ] && ! flock -n "$(maplockpath)" true 2>/dev/null; }
maprec() { jq -c "$@" > "$(mapbuildpath).new" && mv -f "$(mapbuildpath).new" "$(mapbuildpath)" || { rm -f "$(mapbuildpath).new"; return 1; }; } # <jq arguments>...
# The ask, its runner and the stop: lib/testmaphand.sh (mapask(), maprunbuild(), mapquit()), sourced at this file's end.
# The Tests page's Test map part (the snapshot's testMap, lib/snapshot.sh): mapstate() of <dir>, with made, seconds and
# updated for a made map (when it was made, how long its run took, and its last update's {at, seconds, ran}, else null;
# null for a map the project keeps itself); age for a failed state that kept a made map (its commits behind <dir>'s HEAD,
# so the Board offers Update the test map; else none); notMapped (its test files the run could not map, [{file, why}]; [] for none or a map the project keeps itself); tool (the
# coverage tool, else null) and toolWhy (why there is none, else null) unless it is off; a map the project keeps
# itself has no tool, as a build of it is refused (mapask()), and toolWhy says so; own (true for a map the project
# keeps itself, so the Board names it so and offers no build; else false); suiteSec (the seconds of the
# last whole-suite run recorded, mapsuitesec(), else null); and build (the last build by hand's record, else null; one
# whose runner is gone, or no longer holds the lock, as after a restart, is failed, saying so). Exit 1 when the pack
# cannot be read.
mapboard() { # <dir>
  local s st m lang t='' tw='' own=false b p a
  s=$(mapstate "$1") && packget test.map m || return 1
  st=$(jq -r .state <<<"$s")
  if [ "$st" = off ]; then :
  elif [ -n "$m" ]; then own=true; tw="the pack's test.map names a map the project keeps itself ($m): Conveyor does not make it"
  else lang=$(maplang "$1"); if t=$(maptool "$lang" "$1"); then tw=''; else tw=$t; t=''; fi; fi
  if [ "$st" = failed ] && [ -z "$m" ] && a=$(mapread "$1" | jq -c '(.age | numbers) // empty' 2>/dev/null) && [ -n "$a" ]; then
    s=$(jq -c --argjson a "$a" '. + {age: $a}' <<<"$s")
  fi
  b=$(jq -ce 'objects' "$(mapbuildpath)" 2>/dev/null) || b=null
  if [ "$b" != null ] && p=$(jq -er '.pid | numbers' <<<"$b") && { ! kill -0 "$p" 2>/dev/null || ! mapheld; }; then
    b=$(jq -c '. + {state: "failed", reason: "its run stopped before it ended"} | del(.pid)' <<<"$b")
  fi
  jq -c --arg t "$t" --arg tw "$tw" --argjson own "$own" --arg sec "$(mapsuitesec)" --argjson b "$b" --slurpfile m <(if [ "$st" = made ] && [ -z "$m" ]; then cat "$(mappath)" 2>/dev/null; fi) '.
    + (if .state == "made" then {made: ($m[0].made // null), seconds: ($m[0].seconds // null), updated: ($m[0].updated // null), notMapped: [$m[0].notMapped[]? | {file, why}]} else {} end)
    + {tool: (if $t == "" then null else $t end), toolWhy: (if $tw == "" then null else $tw end), own: $own, suiteSec: ($sec | tonumber? // null), build: $b}' <<<"$s"
}
# Why the made map is due to be made again at the next whole run, on stdout (exit 0), else exit 1: it was made under
# another test command, or its last whole build (built, else commit) is not in <dir>'s history, or is more commits
# behind <dir>'s HEAD than the pack's test.mapAge. A project with no made map has none due (setup asks before the first).
mapdue() { # <dir>
  local f age cmd mc n
  f=$(mappath); [ -s "$f" ] || return 1
  packget test.mapAge age test.command cmd || return 1
  mc=$(jq -r '.command // ""' "$f") || return 1
  [ "$mc" = "$cmd" ] || { echo "it was made under another test command ($mc)"; return 0; }
  mc=$(jq -r '.built // .commit | strings' "$f") && [ -n "$mc" ] && n=$(git -C "$1" rev-list --count "$mc..HEAD" 2>/dev/null) \
    || { echo "its commit is not in the history"; return 0; }
  [ "$n" -le "${age:-200}" ] || { echo "it is $n commits old (test.mapAge: ${age:-200})"; return 0; }
  return 1
}
# Before a whole run on main (the whole test on main, the release check) in <worktree>: when the made map is due
# (mapdue()), coverage is turned on for the run itself, into <worktree>.mapcov, through its environment, saying why:
# Node's V8 coverage (NODE_V8_COVERAGE), or Python's coverage.py started in each Python process with dynamic contexts
# (COVERAGE_PROCESS_START, read by a sitecustomize put first on PYTHONPATH; a Python with no coverage module runs as
# it would). maprefresh() makes the map from it after a pass; mapcovoff() turns it off. While a build by hand runs
# (mapheld()), it collects none, saying so. A Go, Rust or Ruby run cannot
# collect coverage a test file at a time so: after it passes, maprefresh() runs its tests again under the language's
# tool, as setup does (mapcollect()), and the run says so. A pack whose test.map is set (off, or a map of its own) has
# none to refresh. A Node or Python run says how far it is (mapstart(), maptick()) at once and then every 2 seconds,
# until mapcovoff().
mapcovon() { # <worktree>
  local m why lang n c=$1.mapcov
  rm -rf "$c"; packget test.map m && [ -z "$m" ] || return 0
  why=$(mapdue "$1") || return 0
  ! mapheld || { echo "conveyor: test map: due, as $why, but a build of it by hand runs (testmap build): this run collects no coverage"; return 0; }
  lang=$(jq -r '.language // ""' "$(mappath)")
  case $lang in
    node) mkdir -p "$c/v8" || return 1; export NODE_V8_COVERAGE=$c/v8 ;;
    python)
      mkdir -p "$c/site" && printf '[run]\nparallel = True\ndynamic_context = test_function\nrelative_files = True\n' > "$c/rc" \
        && printf '%s\n' 'try:' '    import coverage' 'except ImportError:' '    pass' 'else:' '    coverage.process_startup()' > "$c/site/sitecustomize.py" || return 1
      MAPCOV_PATH=${PYTHONPATH-}; export COVERAGE_PROCESS_START=$c/rc COVERAGE_FILE=$c/py.cov PYTHONPATH=$c/site${PYTHONPATH:+:$PYTHONPATH} ;;
    go|rust|ruby) mkdir -p "$c" && echo "$lang" > "$c/lang" && date +%s > "$c/start" || return 1
      echo "conveyor: test map: due, as $why: after the whole run passes, its tests run again under coverage to make it again"; return 0 ;;
    *) echo "conveyor: test map: due, as $why, but a ${lang:-such} whole run cannot collect its coverage: remove $(mappath) and run setup to make it again"; return 0 ;;
  esac
  echo "$lang" > "$c/lang" && date +%s > "$c/start" || return 1
  maptests "$1" "$lang" > "$c/tests" && n=$(wc -l < "$c/tests") && mapstart $((n))
  maptick "$1" "$lang" > /dev/null 2>&1 < /dev/null 8>&- &
  MAPTICK=$!
  echo "conveyor: test map: the whole run collects coverage to make it again, as $why"
}
# While a whole run with coverage on runs in <worktree> (mapcovon()), every 2 seconds, how many of its test files
# (<worktree>.mapcov/tests) have run: Node's, those a V8 coverage file names (node --test runs each test file in a
# process of its own, which writes its file as it ends; a file not yet whole is read again on the next look); Python's,
# those the run's output names (mappyran()); and never fewer than the test files its runner marks as ended (suiteprog(),
# lib/fulltest.sh).
maptick() { # <worktree> <language>
  local wt=$1 lang=$2 c=$1.mapcov r f k got logs=()
  local -A seen=() ran=()
  r="file://$(cd "$wt" && pwd -P)/" || return 1
  while :; do
    case $lang in
      node) for f in "$c"/v8/*.json; do
          [ -e "$f" ] && [ -z "${seen[$f]:-}" ] || continue
          got=$(jq -r --arg r "$r" '.result[]?.url | strings | select(startswith($r)) | ltrimstr($r)' "$f" 2>/dev/null) || continue
          seen[$f]=1
          while IFS= read -r k; do ran[$k]=1; done < <(grep -xF -f "$c/tests" <<<"$got")
        done ;;
      python)
        mapfile -t logs < <(find "$wt.testlog" -maxdepth 1 -type f 2>/dev/null); [ ${#logs[@]} -gt 0 ] || logs=("$wt.test")
        while IFS= read -r k; do ran[$k]=1; done < <(mappyran "$c/tests" "${logs[@]}") ;;
    esac
    k=$(suiteprog "$wt" | jq '.files.done // 0'); [ "${k:-0}" -ge ${#ran[@]} ] 2>/dev/null || k=${#ran[@]}
    mapstep "$k"; sleep 2
  done
}
# The Python test files of <tests file> (one a line) that a run's <logs> name so far, one a line, once each: pytest
# names each test file as it runs it, unittest -v each test's module (tests.test_a for tests/test_a.py).
mappyran() { # <tests file> <log>...
  local k
  sed 's/\.py$//; s|/|.|g; s/$/./' "$1" | cat "$1" - | grep -ohF -f - "${@:2}" 2>/dev/null | sort -u | while IFS= read -r k; do
    [[ $k == *.py ]] || { k=${k%.}; k=${k//.//}.py; }
    echo "$k"
  done | sort -u
}
# The Python test files of <tests file> that pytest's failure lines in <log> name, one a line: `FAILED
# tests/test_bad.py::test_x - <message>` or `ERROR tests/test_bad.py - <message>`. Only the test's id is read, up to
# its first ::, as the message can name another file. The id's path is from pytest's root folder, so a file is named
# when one of the two paths is the other or ends with / and the other.
mappyfailed() { # <tests file> <log>
  awk 'NR == FNR { f[$0]; next }
    /^(FAILED|ERROR) / { p = $2; sub(/::.*/, "", p); lp = length(p)
      for (t in f) { lt = length(t)
        if (t == p || (lt > lp && substr(t, lt - lp) == "/" p) || (lp > lt && substr(p, lp - lt) == "/" t)) print t } }' "$1" "$2" | sort -u
}
# The Python test files of <tests file> that unittest's failure lines in <log> name, one a line: `FAIL: test_x
# (test_bad.BadTests.test_x)` names the test's module from the folder the run started in (discover -s tests gives
# test_bad for tests/test_bad.py), so a file is named when the longest first part of the name in the first brackets
# is the end of its path as a module. Those brackets follow the test's own name: a subtest's line goes on with its
# message and parameters, `FAIL: test_x (test_bad.BadTests.test_x) [m] (x=1)`, which name no module.
# `ERROR: test_bad (unittest.loader._FailedTest...)`, a module that did not import, names it first.
mappyut() { # <tests file> <log>
  awk 'NR == FNR { m = $0; sub(/\.py$/, "", m); gsub("/", ".", m); f[$0] = "." m; next }
    match($0, /^(FAIL|ERROR): [^ ()]+ \([A-Za-z_][A-Za-z0-9_.]*\)/) {
      n = substr($0, 1, RLENGTH); sub(/^[^(]*\(/, "", n); sub(/\)$/, "", n)
      if (n ~ /^unittest\.loader\._Failed/) n = $2
      k = split(n, p, "."); s = ""; got = ""
      for (i = 1; i <= k; i++) { s = s "." p[i]; o = ""
        for (t in f) if (length(s) <= length(f[t]) && substr(f[t], length(f[t]) - length(s) + 1) == s) o = o t "\n"
        if (o != "") got = o }
      printf "%s", got
    }' "$1" "$2" | sort -u
}
mapcovoff() {
  [ -z "${MAPTICK:-}" ] || { kill "$MAPTICK" 2>/dev/null; wait "$MAPTICK" 2>/dev/null; unset MAPTICK; }
  unset NODE_V8_COVERAGE COVERAGE_PROCESS_START COVERAGE_FILE
  [ -z "${MAPCOV_PATH+x}" ] || { if [ -n "$MAPCOV_PATH" ]; then export PYTHONPATH=$MAPCOV_PATH; else unset PYTHONPATH; fi; unset MAPCOV_PATH; }
}
# After a whole run on main that passed with coverage on (mapcovon()), in its worktree: the map is made from that
# run's coverage (Go, Rust, Ruby: from a run of its tests under the language's tool, mapcollect()), saying what it
# mapped; a run whose coverage maps no test file, or that fails, keeps the map there, and says so.
maprefresh() { # <worktree>
  local c=$1.mapcov lang abs sec why ts=() MAPRUN=1
  [ -s "$c/lang" ] || return 0
  lang=$(cat "$c/lang"); sec=$(( $(date +%s) - $(cat "$c/start") ))
  abs=$(cd "$1" && pwd -P) && mapfile -t ts < <(maptests "$1" "$lang")
  case $lang in
    node) mapv8 "$abs" "$c/v8" "${ts[@]}" > "$c/pairs" ;;
    python) (cd "$1" && export COVERAGE_FILE=$c/py.cov && coverage combine --rcfile="$c/rc" && coverage json --rcfile="$c/rc" --show-contexts -o "$c/py.json") > "$c/log" 2>&1 < /dev/null \
      && mappy "$abs" "$c/py.json" "${ts[@]}" > "$c/pairs" ;;
    go|rust|ruby) sec=$SECONDS; mapcollect "$1" "$lang" "$c" > "$c/pairs" 2> "$c/err" || { mapend "$(mapwhy "$c/err" || echo 'the coverage run failed')"; echo "conveyor: test map: not made again: $(cat "$c/err")"; rm -rf "$c"; return 0; }
      sec=$((SECONDS - sec)) ;;
  esac
  # A Node or Python whole run says nothing of the files it could not map: those the map listed, still test files
  # and still not mapped by this run, stay listed.
  case $lang in node|python) jq -c --rawfile p "$c/pairs" --rawfile ts <(printf '%s\n' "${ts[@]}") '[$p | split("\n")[] | split("\t")[0]] as $m
    | ($ts | split("\n")) as $ts | .notMapped[]? | select(.file as $f | ($ts | index($f)) and ($m | index($f) | not))' "$(mappath)" > "$c/skipped" 2>/dev/null || : ;; esac
  # A save that fails says its own error, as mapbuild()'s does.
  if [ ! -s "$c/pairs" ]; then why="the whole run's coverage mapped no test file"
  elif mapwrite "$1" "$c/pairs" "$c/skipped" "$lang" "$sec" 2> "$c/save.err"; then why=''
    mapend
    jq -r '"conveyor: test map: made again from the whole run'\''s coverage: \(.sources | length) source files, \(.tests | length) test files"' "$(mappath)"
  else why="the map could not be written$(mapwhy "$c/save.err" | sed 's/^/: /')"; fi
  [ -z "$why" ] || { mapend "$why"; echo "conveyor: test map: not made again: $why"; }
  rm -rf "$c"
}
# A whole run on main that collected coverage (mapcovon()) but makes no map from it, as it failed or ran short: its
# coverage is dropped, and the map's run is said to have failed, with <why>.
mapstop() { # <worktree> <why>
  [ -e "$1.mapcov" ] || return 0
  rm -rf "$1.mapcov"; mapend "$2"
}
# The map a card's change in <worktree> is read against (testsel()), as {by, sources: {<source>: [<test file>]}, shared:
# [<source>], areas: {<test file>: <area>}, age}: none (no output) with test.map off, or no made map. by is "map"; age is how many commits the made
# map is behind the worktree's HEAD (null for a map of the project's own). A source is shared when more than half the
# mapped tests touch it (a setup, config or helper file most tests read): its change runs the whole suite. areas gives
# each test file a map of lines of areas names the area of the first line that names it, and is {} for a map of
# another kind (fullarea(), lib/areabatch.sh). A map of the
# project's own is a JSON object {"<source>": ["<test file>", ...]}, or lines of areas as .conveyor/engine-areas.json
# holds them: {"area": <name>, "file": <source>}, {"area": <name>, "test": <test file>} (a name with no / is the tracked
# test file of that name), {"area": <name>, "tests": "all"} (every source of the area is shared), {"area": <name>,
# "why": <text>} and {"outside": <path>} (a file no area needs). A map that cannot be read, a line of none of these
# kinds, or a test it names by its name alone (no /) that is no one tracked test file, fails it (exit 1, the reason on
# stdout); a test named by a path is taken as it is, not checked against the tracked files. Given <file>, a map of the
# project's own is read from it in place of the worktree's (testsel(): the map at the change's base); given <commit>
# too, a test it names by its name alone is one tracked at that commit, not in the worktree's index: a map read as
# another commit has it names that commit's tests, and a test the card's change deletes would else fail the whole map.
mapread() { # <worktree> [<file> [<commit>]]
  local m f out age=null sha bare=1 mt in
  packget test.map m || { echo "the pack's test.map could not be read"; return 1; }
  case $m in off) return 0 ;; '') f=$(mappath); [ -s "$f" ] || return 0 ;; *) f=${2:-$1/$m} ;; esac
  if [ -z "$m" ]; then
    sha=$(jq -r '.commit // ""' "$f" 2>/dev/null) && [ -n "$sha" ] && age=$(git -C "$1" rev-list --count "$sha..HEAD" 2>/dev/null) || age=null
  fi
  # The tracked test files, through testpaths() and so names() and the runner list (runnerfiles(), lib/prompts.sh), are
  # read only when a line of areas names a test by its name alone (tfile), as a runner is no test file of that name: no
  # other map needs them (#1650). A map of the project's own is read once here, as <file> can be a pipe (the map at
  # <commit>, by git show) that a second read finds empty (the made map, a file, was read once above for its commit);
  # a file that cannot be read is left to jq, for its error.
  in=$f
  mt=$(cat -- "$f" 2> /dev/null) && in=/dev/stdin
  jq -ne 'any(inputs; type == "object" and (.test | type) == "string" and (.test | contains("/") | not))' "$in" <<<"$mt" > /dev/null 2>&1 || bare=''
  out=$(jq -cs --rawfile ts <([ -z "$bare" ] || if [ -n "${3:-}" ]; then git -C "$1" -c core.quotePath=false ls-tree -r --full-tree --name-only "$3"; else git -C "$1" -c core.quotePath=false ls-files; fi 2>/dev/null | testpaths) --argjson age "$age" --arg f "${m:-$f}" '
    # The tracked test files by base name, built once: a line naming a test by its name alone looks it up there, not
    # by a scan of every file (#1651).
    (reduce ($ts | split("\n")[] | select(. != "")) as $t ({}; .[$t | split("/")[-1]] += [$t])) as $ix
    | def tfile: if contains("/") then . else . as $n | ($ix[$n] // [])
        | if length == 1 then .[0] else error("\($f): \($n) is named, but there is no one tracked test file of that name") end end;
    (if length == 1 and (.[0] | type) == "object" and (.[0].sources | type) == "object" then {sources: .[0].sources, tests: (.[0].tests // []), all: []}
     elif length == 1 and (.[0] | type) == "object" and all(.[0][]; type == "array") then {sources: .[0], tests: ([.[0][][]] | unique), all: []}
     else reduce .[] as $l ({a: {}, areas: {}}; if ($l | type) == "object" and ($l | keys) == ["outside"] then .
         elif ($l | type) == "object" and ($l.area | type) == "string" and ($l | length) == 2 then
           # The file of a test line is found once (tfile); its area is that of the first line that names it.
           if ($l.test | type) == "string" then ($l.test | tfile) as $t | .areas[$t] //= $l.area | .a[$l.area] |= ((. // {files: [], tests: []}) | .tests += [$t])
           else .a[$l.area] |= ((. // {files: [], tests: []}) | if ($l.file | type) == "string" then .files += [$l.file]
             elif $l.tests == "all" then .all = true
             elif ($l.why | type) == "string" then . else error("\($f): not a line of the map: \($l | tojson)") end) end
         else error("\($f): not a line of the map: \($l | tojson)") end)
       | .areas as $ar | .a
       | {sources: (reduce (.[] | .tests as $t | .files[] | [., $t]) as [$s, $t] ({}; .[$s] = ((.[$s] // []) + $t | unique)) | with_entries(select(.value != []))),
          tests: ([.[].tests[]] | unique), all: [.[] | select(.all) | .files[]], areas: $ar} end)
    | (.tests | length) as $n
    | {by: "map", age: $age, sources: .sources, areas: (.areas // {}), shared: (.all + [.sources | to_entries[] | select((.value | length) * 2 > $n) | .key] | unique)}' "$in" <<<"$mt" 2>&1) \
    || { out=${out#jq: error (at *): }; echo "${out:-$f: the test map cannot be read}"; return 1; }
  printf '%s\n' "$out"
}

# The files the test map gives <test file>, one a line (mapread()): those mapped to it and those the map shares with
# most tests. A map the project keeps is read as <commit> has it, with that commit's tests, not as the change in
# <worktree> has them.
maplinked() { # <test file> <commit> <worktree>
  local m
  packget test.map m 2>/dev/null || m=off
  case $m in off | '') mapread "$3" ;; *) mapread "$3" <(git show "$2:$m" 2>/dev/null) "$2" ;; esac 2>/dev/null \
    | jq -r --arg f "$1" '[(.sources | objects | to_entries[] | select(any(.value[]?; . == $f)) | .key), (.shared | arrays | .[] | strings)] | unique[]' 2>/dev/null
}
# The documents (.md, .txt, .rst) <test file> reads, as git pathspecs (mainred.sh brokeby()): each name or glob its
# <text> holds, in any folder, and each document the test map (maplinked()) or the links of <commit>
# (.conveyor/test-links.json) give it, each link key read as a glob among them (docs/**, docs/**/*.*d), as it can
# match a document: such a glob that matches no document adds only commits that change other files, which brokeby()
# counts already. Bug: a glob was kept only when it ended in * or a document's extension, so docs/**/*.*d was dropped.
# Run in the main checkout.
testdocs() { # <test file> <commit> <its text>
  local dx='\.([Mm][Dd]|[Tt][Xx][Tt]|[Rr][Ss][Tt])'
  grep -oE "[A-Za-z0-9_.*-]+$dx" <<<"$3" | sed 's|^|:(top,glob)**/|'
  { maplinked "$1" "$2" . | sed 's/^/:(top,literal)/'
    linkspecs "$1" "$2"
  } | grep -E "($dx|\\*)\$|^:\\(top,glob\\)"
}
# The keys of the links of <commit> (.conveyor/test-links.json) that link <test file>, as git pathspecs: a key with a *
# (LINKRX, lib/prompts.sh) as a glob, whose * and ** git reads as the links do (its ? and [ escaped), any other key as
# it is. ** parts in a row are one (linkparts), and a key ending in /** is also given without it, as the links match a
# itself for a/** and git's glob does not. Bug (#3175): src/x/** was a literal path, so no landing under src/x was found
# to have broken the test.
linkspecs() { # <test file> <commit>
  git show "$2:.conveyor/test-links.json" 2>/dev/null | jq -r --arg f "$1" "$LINKBAD"'objects | to_entries[] | select(any(.value[]?; . == $f)) | .key
    | if contains("*") and (linkbad | not) then linkparts | join("/"), (select(length > 1 and .[-1] == "**") | .[:-1] | join("/"))
      | if contains("*") | not then ":(top,literal)" + . else ":(top,glob)" + gsub("(?<c>[?\\[\\\\])"; "\\\(.c)") end else ":(top,literal)" + . end' 2>/dev/null
}
# The files <test file> reads, as git pathspecs (mainred.sh brokeby()): the file itself, each file name or glob its
# <text> holds, in any folder (not one that is only "*.<extension>", which names every file of a kind), and each file
# the test map (maplinked()) or the links of <commit> (.conveyor/test-links.json) give it. Run in the main checkout.
testinputs() { # <test file> <commit> <its text>
  printf ':(top,literal)%s\n' "$1"
  grep -oE '[A-Za-z0-9_.*-]+\.[A-Za-z][A-Za-z0-9]*' <<<"$3" | grep -vE '^\*\.' | sort -u | sed 's|^|:(top,glob)**/|'
  { maplinked "$1" "$2" . | sed 's/^/:(top,literal)/'
    linkspecs "$1" "$2"
  } | sort -u
}

# The files of <lines> (one a line), the first 12 joined by ", ", and how many more there are.
briefcap() { # <lines>
  awk 'NR <= 12 { printf "%s%s", (NR > 1 ? ", " : ""), $0 } NR > 12 { n++ } END { if (n) printf " and %d more", n }' <<<"$1"
}
# The files of <lines> (one a line, each with or without its lines, briefat()'s file:12,40) that refer to a named file,
# as the brief lists them: every code file, then test files (testpaths(): a suite runner or a document is no test file), then data and text (JSON, YAML, TOML, CSV, text), each
# part in the order given, with only the tests and data cut at 12 (briefcap()). The code files are the callers a
# builder needs, and a file that many source has more than 12 of equal rank (conveyor/lib/control.sh: 30 commands).
briefrank() { # <lines>
  local r code
  r=$(awk 'NR == FNR { t[$0]; next } { k = $0; sub(/:[0-9,]+$/, "", k); print ((k in t) ? 1 : (k ~ /\.(json|jsonl|ya?ml|toml|csv|txt)$/) ? 2 : 0) "\t" $0 }' \
    <({ sed -E 's/:[0-9,]+$//' <<<"$1" | testpaths 2> /dev/null || :; echo; }) <(printf '%s\n' "$1") | sort -s -t$'\t' -k1,1n)
  code=$(awk '/^0\t/ { sub(/^0\t/, ""); printf "%s%s", (n++ ? ", " : ""), $0 }' <<<"$r")
  r=$(awk '!/^0\t/ { sub(/^[0-9]\t/, ""); print }' <<<"$r")
  printf '%s%s' "$code" "$([ -z "$r" ] || printf '%s%s' "${code:+, }" "$(briefcap "$r")")"
}
# Recheck each batched match against the source text alone. A BASH_SOURCE reference
# also counts for a duplicate basename when it comes from the file's own folder.
briefmatches() { # <path> <reference pattern> <own-folder pattern>
  path=$1 ref=$2 own=$3 awk '
    function dir(p) { sub(/[^/]*$/, "", p); return p }
    { line = $0; sub(/^[^:]*:[0-9]+:/, "", line); file = $0; sub(/:[0-9]+:.*$/, "", file) }
    file != ENVIRON["path"] && (line ~ ENVIRON["ref"] || (dir(file) == dir(ENVIRON["path"]) && line ~ ENVIRON["own"]))'
}
# The files with a line of <git grep -n output> that is code: no line of a Markdown file, and none that starts with a
# comment mark (# // * /*), as a word in a comment is no caller. Reads the grep's lines on stdin; with lines, those lines.
briefcode() { # [lines]
  grep -vE -e '^[^:]*\.md:' -e '^[^:]*:[0-9]+:[[:space:]]*(#|//|\*|/\*)' | if [ "${1:-}" = lines ]; then cat; else cut -d: -f1 | sort -u; fi
}
# <files> (one a line, in their order), each with its first two lines in <git grep -n output> (stdin), as file:12 or
# file:12,40, so the builder opens it there with no search of its own; a file with no line there, as it is.
briefat() { # <files>
  LC_ALL=C sort -t: -k1,1 -k2,2n | awk -F: 'FILENAME == ARGV[2] { print $0 l[$0]; next }
    $2 ~ /^[0-9]+$/ && !(($1 FS $2) in s) && n[$1]++ < 2 { s[$1 FS $2]; l[$1] = l[$1] (n[$1] > 1 ? "," : ":") $2 }' - <(printf '%s\n' "$1")
}
# <text> with each character that is special in an extended regular expression escaped.
briefesc() { # <text>
  sed 's/[].[\*^$+?(){}|]/\\&/g' <<<"$1"
}
# An extended regular expression for a reference to the tracked file <path> in code: its name alone (control.sh), after
# a directory path that ends its own (lib/control.sh, conveyor/lib/control.sh), after a shell variable ($DIR/control.sh,
# "$HERE/lib/control.sh", "$HERE/../lib/control.sh", "${BASH_SOURCE[0]%/*}/control.sh") or after a closing paren or
# quote. A same-named file of another directory (commands/control.sh) is none of these. When another tracked file of <worktree> has the same name, the name
# alone (control.sh) or after a variable says nothing of which one it is, so only a path that ends its own counts, with
# or without a variable before it.
briefref() { # <basename count> <path>
  local same=$1 f=$2 b d sfx='' q="'" end='([^A-Za-z0-9_.-]|\.([^A-Za-z0-9_]|$)|$)' v
  v="(\\\$[A-Za-z_][A-Za-z0-9_]*|\\\$\\{[^}]*\\}|[)\"$q])/(\\.\\./)*"
  b=$(briefesc "${f##*/}")
  d=${f%/*}; [ "$d" != "$f" ] || d=''
  while [ -n "$d" ]; do
    sfx+="${sfx:+|}$(briefesc "$d")/"
    [[ $d == */* ]] && d=${d#*/} || d=''
  done
  if [ "$same" -gt 1 ] && [ -n "$sfx" ]; then printf '%s' "(^|[^A-Za-z0-9_./-])($sfx)$b$end|$v($sfx)$b$end"
  else printf '%s' "(^|[^A-Za-z0-9_./-])(${sfx:-^})?$b$end|$v${sfx:+($sfx)?}$b$end"; fi
}
# The ast-grep the brief's searches use: the plugin's bin/ast-grep, when it runs (ast-grep is installed). Fails when not.
briefsgbin() { local b; b=$(sgbindir) && echo "$b/ast-grep"; } # sgbindir(): lib/agy.sh
# The ast-grep rules (scan --rule) for definitions (def-<language>-<name>) and calls (call-<language>-<name>) of
# the function <name>, for each language hooks/ast-grep.sh lists that has functions; CSS, HCL, HTML, JSON, Markdown and
# YAML have none of their own, so their files keep the text search. A call is the name alone in the call's function
# place (a shell command's name, also in $( )), as the text search's name( is: not obj.name(). Each rule was checked
# against ast-grep 0.51.3 on a file of its language with a definition, a call, a comment and a string.
briefsgrules() { # <name>
  local l d c x r="regex: '^$1\$'" ex="kind: arguments, inside: {kind: call, has: {field: target, regex: '^defp?\$'}}"
  while IFS='|' read -r l d c; do
    for x in $l; do printf 'id: def-%s-%s\nlanguage: %s\nrule: %s\n---\nid: call-%s-%s\nlanguage: %s\nrule: %s\n---\n' "$x" "$1" "$x" "${d//@/$r}" "$x" "$1" "$x" "${c//@/$r}"; done
  done <<EOF
bash|{kind: function_definition, has: {field: name, @}}|{kind: command_name, @}
c cpp|{kind: function_declarator, has: {field: declarator, @}}|{kind: call_expression, has: {field: function, @}}
csharp|{any: [{kind: method_declaration}, {kind: local_function_statement}], has: {field: name, @}}|{kind: invocation_expression, has: {field: function, @}}
dart|{kind: function_signature, has: {field: name, @}}|{kind: call_expression, has: {field: function, @}}
elixir|{kind: call, has: {field: target, @}, inside: {$ex}}|{kind: call, has: {field: target, @}, not: {inside: {$ex}}}
go|{any: [{kind: function_declaration}, {kind: method_declaration}], has: {field: name, @}}|{kind: call_expression, has: {field: function, @}}
haskell|{kind: function, has: {field: name, @}}|{kind: apply, has: {field: function, @}}
java|{kind: method_declaration, has: {field: name, @}}|{kind: method_invocation, has: {field: name, @}, not: {has: {field: object, regex: ''}}}
javascript typescript tsx|{any: [{kind: function_declaration}, {kind: generator_function_declaration}, {kind: method_definition}, {kind: variable_declarator, has: {field: value, any: [{kind: arrow_function}, {kind: function_expression}]}}], all: [{has: {field: name, @}}]}|{kind: call_expression, has: {field: function, @}}
kotlin|{kind: function_declaration, has: {kind: simple_identifier, @}}|{kind: call_expression, has: {kind: simple_identifier, @}}
lua|{kind: function_declaration, has: {field: name, @}}|{kind: function_call, has: {field: name, @}}
nix|{kind: binding, all: [{has: {field: expression, kind: function_expression}}, {has: {field: attrpath, @}}]}|{kind: apply_expression, has: {field: function, @}}
php|{any: [{kind: function_definition}, {kind: method_declaration}], has: {field: name, @}}|{kind: function_call_expression, has: {field: function, @}}
python|{kind: function_definition, has: {field: name, @}}|{kind: call, has: {field: function, @}}
ruby|{any: [{kind: method}, {kind: singleton_method}], has: {field: name, @}}|{kind: call, has: {field: method, @}, not: {has: {field: receiver, regex: ''}}}
rust|{kind: function_item, has: {field: name, @}}|{kind: call_expression, has: {field: function, @}}
scala|{kind: function_definition, has: {field: name, @}}|{kind: call_expression, has: {field: function, @}}
solidity|{kind: function_definition, has: {field: name, @}}|{kind: call_expression, has: {field: function, @}}
swift|{kind: function_declaration, has: {field: name, @}}|{kind: call_expression, has: {kind: simple_identifier, @}}
zig|{kind: function_declaration, has: {field: name, @}}|{kind: call_expression, has: {field: function, @}}
EOF
}
# Scan the union of tracked files containing any requested word. Rule IDs carry the
# name so a line that calls two functions contributes to both. Files with applied
# rules use syntax results in place of text matches.
briefsg() { # [--member] <worktree> <word matches> <name>...
  local wt s t files rc=0 n mem=''
  [ "${1:-}" != --member ] || { mem=1; shift; }
  wt=$1
  [ -n "$2" ] || return 0
  s=$(briefsgbin 2>/dev/null) || return 1
  mapfile -t files < <(cut -d: -f1 <<<"$2" | uniq)
  shift 2
  t=$(mktemp -d) || return 1
  # A run that read its files ends its report with the file summary line and names no error (a missing file is an
  # ERROR line with exit 0).
  # A single inline argument can exceed the system limit with 20 sets of rules.
  for n in "$@"; do briefsgrules "$n"; [ -z "$mem" ] || callersmemberrules "$n"; done > "$t/rules.yml" &&
    (cd "$wt" && "$s" scan --rule "$t/rules.yml" --json=stream --inspect entity -- "${files[@]}" > "$t/out" 2> "$t/err") || rc=1
  if [ "$rc" = 0 ] && grep -q '^sg: summary|file:' "$t/err" && ! grep -q '^ERROR' "$t/err"; then
    sed -n 's/^sg: entity|file|\(.*\): language=[^,]*,appliedRuleCount=[1-9][0-9]*$/file\t\1/p' "$t/err"
    jq -r '(.ruleId | split("-")) as $r | "\($r[2])\t\($r[0])\t\($r[1])\t\(.file):\(.range.start.line + 1):\(.lines | split("\n")[0])"' "$t/out" || rc=1
  else rc=1; fi
  rm -rf "$t"
  return "$rc"
}
# The lines of <git grep -n output> (stdin) in no file of <briefsg() output>: the files the syntax search covers.
briefsgout() { # <briefsg() output>
  awk -F'\t' 'FILENAME == ARGV[1] { if ($1 == "file") p[$2]; next } { f = $0; sub(/:[0-9]+:.*$/, "", f) } !(f in p)' <(printf '%s\n' "$1") -
}
# The files that call the function <name>, one a line with its first lines (briefat()): a shell command (a *.sh or *.bash file, the name at the start
# of a line, or after ; & | ( { ! then do else if while until, and followed by a space, a ; & or the end) and, in any
# other file but a Markdown page, a call written name( that is not a definition. Not a line in a comment. With ast-grep
# installed (<briefsg() output>), a file the syntax search covers has the calls it found in place of the text
# search's, so not a name in a comment or a string. A function that
# only shell files (<defs>, one a line) define has no caller in a file of another language, whose own name( is another
# function, so that search runs only when <defs> is empty or names a file that is not shell. A file whose only match is
# the name alone on a line (a word in a list of commands) comes after the files with a call that has more on its line.
briefcalls() { # <uncovered word matches> <name> <defs> <briefsg output> <definition pattern>
  local n=$2 defs=$3 sg=${4-} lines lang=bash
  lines=$(grep -E "^[^:]*\\.(sh|bash):[0-9]+:(.*[;&|({]|(.*[[:space:]])?(then|do|else|if|while|until|!))?[[:space:]]*${n}([[:space:]]|;|&|$)" <<<"$1")
  if [ -z "$defs" ] || grep -qvE '\.(sh|bash)$' <<<"$defs"; then
    lines+=$'\n'$(grep -vE '^[^:]*\.(md|sh|bash):' <<<"$1" | grep -E "^[^:]*:[0-9]+:(.*[^A-Za-z0-9_.\$])?${n}[[:space:]]*\\(")
    lang=''
  fi
  lines=$(grep -vE "$5" <<<"$lines")
  sg=$(awk -F'\t' -v l="$lang" '$1 == "call" && (l == "" || $2 == l) { sub(/^[^\t]*\t[^\t]*\t/, ""); print }' <<<"$sg")
  [ -z "$sg" ] || lines=$(printf '%s\n%s\n' "$lines" "$sg" | grep .)
  # The files with a match that is more than the name alone, then the others, each with its first lines (briefat()).
  briefat "$(awk 'FILENAME == ARGV[1] { print; seen[$0]; next } !($0 in seen)' \
    <(grep -vE -e "^[^:]*:[0-9]+:[[:space:]]*${n}[[:space:]]*$" <<<"$lines" | briefcode) <(briefcode <<<"$lines"))" < <(briefcode lines <<<"$lines")
}
# Read only identifiers from added declarations and Git's enclosing function hints.
brieffunctions() { # <worktree> <commit>
  git -C "$1" show --format= --first-parent --no-renames --no-color --no-ext-diff --no-textconv -U0 "$2" |
    awk '/^@@ / { sub(/^@@ .* @@ /, ""); h = 1 }
      /^diff --git / { h = 0 }
      h && /^\+/ { sub(/^\+/, "") }
      !h || /^-/ { next }
      { sub(/^[ \t]*/, "")
        sub(/^((export|async|pub|static|public|private) +)+/, "")
        if (/^(const|let|var) +[A-Za-z_][A-Za-z_0-9]* *=.*=>/) sub(/^[a-z]+ +/, "")
        else if (!sub(/^(function|def|func|fn) +/, "") && !/^[A-Za-z_][A-Za-z_0-9]* *\(\) *\{/) next
        if (match($0, /^[A-Za-z_][A-Za-z_0-9]*/)) { n = substr($0, 1, RLENGTH); if (!seen[n]++) print n }
      }'
}

# Use the lint counter and its exemptions, with a warning at 90% of the limit.
briefsizes() { # <worktree> <named paths...>
  local wt=$1 entries e lim ex f rows rc
  local -A named=()
  local -a paths
  shift
  for f; do named[$f]=1; done
  entries=$(lintsizeentries) || return 1
  while IFS= read -r e; do
    [ -n "$e" ] || continue
    lim=$(jq -r .limit <<<"$e")
    ex=$(jq -r .exempt <<<"$e")
    paths=()
    while IFS= read -r -d '' f; do
      [ -z "${named[$f]:-}" ] || paths+=("$f")
    done < <(lintsizefiles "$wt" "$e")
    rc=0
    rows=$(lintsize "$wt" "$(((lim * 9 - 1) / 10))" "$ex" "${paths[@]}") || rc=$?
    [ "$rc" -le 1 ] || return 1
    awk -v lim="$lim" -F ':[0-9]+: size ' 'NF == 2 { print $1 "\t" (lim - $2) "\t" lim }' <<<"$rows"
  done <<<"$entries"
}

briefprevious() { # <worktree> <issue json> [<verified parent issue json>]
  local wt=$1 refs rows ref sha short files tests funcs out='' parent siblings
  refs=$(jq -c "$DEPS"'needs + carddeps' <<<"$2") || return 1
  if [ -n "${3:-}" ]; then
    parent=$(jq -er '.number | numbers | select(. > 0)' <<<"$3") || return 1
    siblings=$({
      endedrecs && stdb ask issue retried "$parent" -- issue cards "$parent"
      if [ -f "$TACARDS" ]; then jq -c '.cards[]' "$TACARDS"; fi
    } | jq -nc --argjson p "$parent" --arg c "${c:-}" --argjson current "$(jq '.number' <<<"$2")" '
      [inputs | if .issue == $p and .result == "split" then
          (.split // .grown) | (.filed[]?, .cards[]?)
        elif .parent == $p and .label == "Split part of #\($p)" then .card
        else empty end | select(. != null and . != $current and . != $c)] | unique') || return 1
    refs=$(jq -c --argjson s "$siblings" '. + ($s - .)' <<<"$refs") || return 1
  fi
  [ "$refs" != '[]' ] || return 0
  rows=$({
    landedall | jq -Rc 'split("\t") | {card: .[0], issue: (.[1]|tonumber), sha: .[2], time: .[3], step: "landed"}' &&
      olds && recs
  } | jq -rn --argjson refs "$refs" '
    [inputs | select(.step == "landed" and ((.issue | IN($refs[])) or (.card | IN($refs[]))))] as $lines
    | $refs[] as $r | [$lines[] | select(.issue == $r or .card == $r)] | max_by(.time)
    | select(.sha | strings | test("^([a-f0-9]{40}|[a-f0-9]{64})$"))
    | [($r | if type == "number" then "#\(.)" else . end), .sha] | @tsv') || return 1
  while read -r ref sha; do
    [ -n "$sha" ] || continue
    git -C "$wt" merge-base --is-ancestor "$sha" "refs/heads/$BRANCH" &&
      git -C "$wt" merge-base --is-ancestor "$sha" HEAD || continue
    short=$(git -C "$wt" rev-parse --short "$sha") || return 1
    files=$(git -C "$wt" show --format= --first-parent --no-renames --name-only "$sha") || return 1
    tests=$(testpaths <<<"$files") || return 1
    funcs=$(brieffunctions "$wt" "$sha") || return 1
    [ -n "$out" ] || out=$'\n\n# Landed predecessor changes\nUse these hints on '"$BRANCH"' as a starting point. Check the full scope in the issue.'
    out+=$'\n'"- $ref ($short)"
    [ -z "$funcs" ] || out+=" functions: $(paste -sd, - <<<"$funcs")"
    [ -z "$tests" ] || out+=" tests: $(paste -sd, - <<<"$tests")"
    out+=" files: $(paste -sd, - <<<"$files")"
    if [ ${#out} -gt 2000 ]; then out="${out:0:1997}..."; break; fi
  done <<<"$rows"
  printf '%s' "$out"
}

# The build brief's starting point (card(), cardbuild()): for each tracked file (with or without a :line) and each
# function (name() or name(args)) the issue names, in backticks or bare, the files that define it, the files that call
# it, each with its first two lines there (file:12,40) (a call of a function; a file that names another by its
# path or name) and the test files the test map (mapread())
# ties to its file, one line each. The text says it is a starting point, never the scope: a call made by a name built at
# run time, or in another language, is not found. Scan the part before its parent. Landed dependencies get their
# own section even when the caller search finds nothing.
startbrief() { # <worktree> <issue json> [<parent issue json>]
  local wt=$1 toks t n defs dl hits tests m out='' lines='' fns=() files=() d sg mode left lim sizes
  local args=() refs=() own=() matches words uncovered syntax defpattern i counts=() filespec
  local -A room=()
  mapfile -t toks < <(jq -r '[.title, .body] | map(strings) | join("\n") as $x
    | [($x | scan("`([^`\n]+)`") | .[0]), ($x | scan("(?<![A-Za-z0-9_.])[A-Za-z_][A-Za-z0-9_]*\\(\\)"))
       , ($x | scan("\\.?[A-Za-z0-9_][A-Za-z0-9_./-]*[A-Za-z0-9_](?::[0-9]+(?:-[0-9]+)?)?") | select(test("[./]")))] | unique | .[:80][]' <<<"$2
${3:-}")
  for t in "${toks[@]}"; do
    [[ $t =~ ^(.+):[0-9]+(-[0-9]+)?$ ]] && t=${BASH_REMATCH[1]}
    if [[ $t =~ ^([A-Za-z_][A-Za-z0-9_]*)\(.*\)$ ]]; then fns+=("${BASH_REMATCH[1]}"); else files+=("$t"); fi
  done
  packget test.map mode || return 1
  m=$(mapread "$wt") || { printf '\nTest map unavailable: %s\n' "$m"; m=''; }
  if [ ${#files[@]} -gt 0 ]; then
    # Each path, ./ cut: its tracked file, else the one that ends with it (lib/x.sh: conveyor/lib/x.sh), none if two do.
    mapfile -t counts < <(git -C "$wt" ls-files -- 2>/dev/null | awk 'NR == FNR { sub(/^(\.\/)+/, ""); if ($0 != "") { t[$0]; f[++k] = $0 } next }
      { base = $0; sub(/^.*\//, "", base); count[base]++; if ($0 in t) x[$0] = $0; s = $0; while (sub(/^[^\/]*\//, "", s)) if (s in t) { c[s]++; u[s] = $0 } }
      END { for (s in c) if (c[s] == 1 && !(s in x)) x[s] = u[s]
        for (i = 1; i <= k && n < 20; i++) if (f[i] in x && !seen[x[f[i]]]++) { base = x[f[i]]; sub(/^.*\//, "", base); print count[base], x[f[i]]; n++ } }' <(printf '%s\n' "${files[@]}") -)
    files=()
    for filespec in "${counts[@]}"; do
      t=${filespec#* }
      files+=("$t")
      refs+=("$(briefref "${filespec%% *}" "$t")")
      own+=("\\\$\\{BASH_SOURCE(\\[0\\])?%/\\*\\}/$(briefesc "${t##*/}")([^A-Za-z0-9_.-]|$)")
      args+=(-e "${refs[-1]}" -e "${own[-1]}")
    done
    if [ "${#files[@]}" -gt 0 ]; then
      matches=$(git -C "$wt" -c core.quotePath=false grep -nIE "${args[@]}" -- . ':(exclude)*.md' | briefcode lines)
      sizes=$(briefsizes "$wt" "${files[@]}") || printf '\nCould not read lint size limits or count named files.\n'
      while IFS=$'\t' read -r t left lim; do
        [ -n "$t" ] || continue
        if [ "$left" -lt 0 ]; then room[$t]="$((-left)) lines over the $lim-line limit"
        else room[$t]="lines left: $left (limit $lim)"; fi
      done <<<"$sizes"
    fi
    for i in "${!files[@]}"; do
      t=${files[i]}
      hits=$(briefmatches "$t" "${refs[i]}" "${own[i]}" <<<"$matches")
      hits=$(briefat "$(briefcode <<<"$hits")" <<<"$hits"); out=''; [ -z "$hits" ] || out="named in $(briefrank "$hits")"
      tests=''
      [ -z "$m" ] || tests=$(jq -r --arg f "$t" '.sources | objects | .[$f] // [] | .[]' <<<"$m")
      [ -z "$tests" ] || out+="${out:+; }mapped test files $(briefcap "$tests")"
      [ -z "${room[$t]:-}" ] || out+="${out:+; }${room[$t]}"
      [ -z "$out" ] || lines+=$'\n'"- \`$t\`: $out"
    done
  fi
  mapfile -t fns < <(printf '%s\n' "${fns[@]}" | awk 'NF && !seen[$0]++ && ++n <= 20')
  args=()
  for n in "${fns[@]}"; do args+=(-e "$n"); done
  if [ "${#args[@]}" -gt 0 ]; then
    matches=$(git -C "$wt" -c core.quotePath=false grep -nwIF "${args[@]}")
    syntax=$(briefsg "$wt" "$matches" "${fns[@]}") || syntax=''
  fi
  for n in "${fns[@]}"; do
    words=$(awk -v n="$n" '{ s = $0; sub(/^[^:]*:[0-9]+:/, "", s) } s ~ ("(^|[^[:alnum:]_])" n "([^[:alnum:]_]|$)")' <<<"$matches")
    defpattern="^[^:]*:[0-9]+:([[:space:]]*(function[[:space:]]+)?${n}[[:space:]]*\\(\\)|.*(function|def|func|fn)[[:space:]]+${n}([^A-Za-z0-9_]|$))"
    # Skip syntax-covered files before the costly regexes on minified lines. Test hints still use all word hits.
    sg=$(awk -F'\t' -v n="$n" '$1 == "file" && NF == 2 { print; next } $1 == n { sub(/^[^\t]*\t/, ""); print }' <<<"$syntax")
    uncovered=$(briefsgout "$sg" <<<"$words")
    dl=$({ grep -E "$defpattern" <<<"$uncovered"; awk -F'\t' '$1 == "def" { print $3 }' <<<"$sg"; } | grep .)
    defs=$(cut -d: -f1 <<<"$dl" | grep . | LC_ALL=C sort -u) # bare, for the callers' search and the test map; dl, file:line, for the list
    hits=$(briefcalls "$uncovered" "$n" "$defs" "$sg" "$defpattern")
    out=''
    [ -z "$defs" ] || out="defined in $(briefcap "$(briefat "$defs" <<<"$dl")")"
    [ -z "$hits" ] || out+="${out:+; }called in $(briefcap "$hits")"
    tests=''
    [ -z "$m" ] || [ -z "$defs" ] || tests=$(mapfile -t d <<<"$defs"; jq -r '.sources as $s | [$ARGS.positional[] as $f | ($s | objects | .[$f] // [])[]] | unique[]' --args "${d[@]}" <<<"$m")
    [ -z "$tests" ] || out+="${out:+; }mapped test files $(briefcap "$tests")"
    if [ "$mode" = off ]; then
      tests=$(cut -d: -f1 <<<"$words" | uniq | testpaths)
      [ -z "$tests" ] || out+="${out:+; }tests naming it (hints only, map off): $(briefcap "$tests")"
    fi
    [ -z "$out" ] || lines+=$'\n'"- \`$n()\`: $out"
  done
  [ -z "$lines" ] || printf '\n\n# Where to start: callers and mapped tests\nThe issue names these files and functions. The list is a starting point, not the scope: it can miss a caller (a name built at run time, a call in another language) and a test. Check it against the code, and change only what the issue asks for.%s\n' "$lines"
  briefprevious "$wt" "$2" "${3:-}"
}
. "${BASH_SOURCE[0]%/*}/testmaphand.sh" || return 1 # mapask(), maprunbuild(), mapquit(), mapwhole(), mapredo()
