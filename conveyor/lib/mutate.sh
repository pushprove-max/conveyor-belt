# SPDX-License-Identifier: Apache-2.0
# Mutation checks of test files (README.md, Mutation checks): does a test file fail when the code it tests is changed?
# `conveyor.sh mutate <test file>` checks one file now. The Board asks for files with `mutate ask`.
# One check: the source files the test file covers (mutsources()), up to MUTMAX mutants of them, one line each
# (jq/mutants.jq), picked at random with a seed it records (mutsample()), each applied in a worktree of main's commit
# ($CARDS/mutate/<id>, removed when the check stops or ends) and the test file run alone there through the pack's
# test.fileCommand on a test slot (mutone()): killed (a named test case of the file failed), survived (it passed) or no
# result (it timed out, failed with no named case of the file, could not run, or gave no evidence). The file is first run with no mutant: a file that fails so says nothing of its mutants, and the check
# ends failed. A source of a kind the rules do not read (not shell, JavaScript or TypeScript) is not mutated.
# A mutant starts only when no card of this project is in its build or test step, no test run of any project on the
# machine asks for a test slot or holds one (mutheld()). A slot request stops a running mutant. Ask again to resume on the
# commit it began on. One check runs at a time ($MUTS/lock).
# Each check's record, in $MUTS/<id>.json: {id, action: "mutate", file, project, at (its start), sha (main's commit it
# checks), seed, state (running, stopped, done or failed), pid (while it runs), reason (stopped or failed: why), base
# (the run with no mutant: pass, fail or null before it), next (the index of the next mutant to run), mutants (each
# {source, line, kind, before, after}), tried, killed, survived (each mutant that survived, as mutants has it),
# noresult, notMutated (the sources of a kind the rules do not read), blobs (the test file's and its sources' blobs at
# sha), end}.
MUTMAX=20
MUTSH='\.(sh|bash)$'
MUTJS='\.(js|mjs|cjs|jsx|ts|tsx|mts|cts)$'
mutkind() { # <path>: sh or js; 1 for a kind the rules do not read
  if [[ $1 =~ $MUTSH ]]; then echo sh
  elif [[ $1 =~ $MUTJS ]]; then echo js
  else return 1; fi
}
MUTNAMES='def istest: split("/")[-1] | test("\\.(test|spec)\\.");
  def stem: split("/")[-1] | sub("\\.(test|spec)\\..*$"; "");'
# The source files <test file> covers, in <worktree>, one a line: each tracked file it imports (JavaScript or
# TypeScript: from, import or require of a path that starts with ./ or ../, with or without its extension or
# /index) or sources (shell: `. <path>` or `source <path>`; a path that starts with a variable or a $( ) is read from
# after it, beside the test file, from the top, or as the one tracked file whose path ends so). None of those: the
# tracked files whose name is the test file's up to .test. or .spec. Never a test file.
mutsources() { # <worktree> <test file>
  local k
  k=$(mutkind "$2") || k=''
  jq -rn --rawfile src "$1/$2" --arg t "$2" --arg k "$k" --rawfile ls <(git -C "$1" -c core.quotePath=false ls-files) '
    ($ls | split("\n") | map(select(. != ""))) as $all | ($all | map({key: ., value: true}) | from_entries) as $has
    | def norm: split("/") | reduce .[] as $p ([]; if $p == "" or $p == "." then . elif $p == ".." then .[:-1] else . + [$p] end) | join("/");
      def rel($p): ($t | split("/") | .[:-1] | join("/")) as $d | (if $d == "" then $p else $d + "/" + $p end) | norm;
      '"$MUTNAMES"'
    [ if $k == "js" then
        $src | scan("(?:\\bfrom\\s*|\\brequire\\s*\\(\\s*|\\bimport\\s*\\(\\s*|\\bimport\\s+)[\"\\x27\\x60](\\.{1,2}/[^\"\\x27\\x60]+)[\"\\x27\\x60]")[0] | rel(.) as $b
        | first(($b, $b + (".js", ".mjs", ".cjs", ".jsx", ".ts", ".tsx", ".mts", ".cts"), $b + "/index" + (".js", ".mjs", ".ts", ".tsx", ".jsx")) | select($has[.]))
      elif $k == "sh" then
        $src | split("\n")[] | capture("^\\s*(\\.|source)\\s+(?<p>.+)$").p | sub("\\s*(\\|\\||&&|;|\\s#).*$"; "") | gsub("[\"\\x27]"; "")
        | if test("\\$") then sub("^.*(\\)|\\}|\\$[A-Za-z_][A-Za-z0-9_]*)/"; "") | select(test("\\$") | not) | . as $r
            | first((rel($r), ($r | norm)) | select($has[.])) // ([$all[] | select(endswith("/" + $r))] | if length == 1 then .[0] else empty end)
          else first((rel(.), norm) | select($has[.])) end
      else empty end ] | map(select(istest | not)) | unique
    | if . != [] then . else ($t | stem) as $s | [$all[] | select((istest | not) and (split("/")[-1] | startswith($s + ".")))] end
    | .[]'
}
# The check's mutants, as its record keeps them: those of each source <worktree> has (jq/mutants.jq), up to MUTMAX
# picked at random from <seed> (a Fisher-Yates shuffle cut short, on the Park-Miller generator, so a seed picks the
# same mutants on any machine). Sets MUT_LIST (a JSON list) and MUT_NOT (the sources not mutated).
mutsample() { # <worktree> <seed> <source>...
  local wt=$1 s=$2 f k all='' not=() p
  shift 2
  jqran p mutants.jq || return 1 # the file at the loop's commit (jqran(), lib/paths.sh), not the checkout's, which a landing moves on
  for f in "$@"; do
    if k=$(mutkind "$f"); then all+=$(jq -Rnc --arg kind "$k" "$p" < "$wt/$f" | jq -c --arg s "$f" '{source: $s} + .')$'\n' || return 1
    else not+=("$f"); fi
  done
  MUT_NOT=$(jq -cn '$ARGS.positional' --args "${not[@]}")
  MUT_LIST=$(printf '%s' "$all" | jq -cs --argjson s "$s" --argjson n "$MUTMAX" '
      reduce range(0; [$n, length] | min) as $i ({a: ., x: $s};
        .x = (.x * 16807) % 2147483647 | ($i + (.x % ((.a | length) - $i))) as $j | .a[$i] as $t | .a[$i] = .a[$j] | .a[$j] = $t)
      | .a[:$n]')
}
# Why no mutant may start now, printed, and 0; 1 when one may. [steps]: the steps of a card that hold it back (build
# and test; with test alone, a mutant that runs is stopped only by a card that asks for a slot). A card's step is its live record's ($CARDS/<card>.live). A test run of any project on the machine, which
# shares the test slots, holds it back too while it asks for a slot or holds one (slot_ask(), lib/slots.sh).
mutheld() { # [steps, as an extended pattern: build|test]
  local f s
  for f in "$CARDS"/*.live; do
    [ -e "$f" ] && s=$(jq -r '.step | strings' "$f" 2>/dev/null) || continue
    [[ $s =~ ^(${1:-build|test})$ ]] || continue
    f=${f##*/}; echo "card ${f%.live} is in its $s step"; return 0
  done
  [ -n "${SLOT_DIR:-}" ] || slot_pool > /dev/null 2>&1 || :
  if [ -n "${SLOT_DIR:-}" ] && s=$(slot_asked); then echo "$s test run(s) on this machine ask for a test slot or hold one"; return 0; fi
  return 1
}
# The test file <file> run alone in <worktree> as it is now, on a test slot, as `testaction run` runs one (tests());
# MUT_RES is killed (non-zero completed run, not exit 124/126/127, a signal or TESTRUN cannotrun, where testfails()
# reports a non-empty named failed case for <file>), survived (exit 0 completed run), noresult (any other error,
# timeout, file-only or other-file failure, or missing evidence) or stopped: a card asked for a slot while it ran
# (MUT_WHY says which), and it was ended at once, with every process it started, so the slot is free for the card. Its
# list names every other test file of the worktree (those mutfile() takes) as passed, so no test the mutant's change
# selects runs beside it, and only <file> can kill it. The run makes no ask (MUT_RUN, tests()), so it does not hold back
# itself or another project's check.
mutone() { # <worktree> <file>
  local wt=$1 f=$2 tp x s w a ls=() tf; local -A pt=()
  MUT_WHY=''
  ! haspatterns || while IFS= read -r x; do [ -z "$x" ] || pt[$x]=1; done < <(git -C "$wt" -c core.quotePath=false ls-files | testpaths 2>/dev/null)
  { printf 'fail\t%s\n' "$f" && git -C "$wt" -c core.quotePath=false ls-files \
      | while IFS= read -r x; do [[ $x != "$f" ]] && [[ ${x##*/} =~ \.(test|spec)\. || -n ${pt[$x]:-} ]] || continue; printf 'pass\t%s\n' "$x"; done; } > "$wt.rerun" \
    && rm -rf "$wt.res" "$wt.test" "$wt.testlog" || { MUT_RES=noresult; return; }
  # shellcheck disable=SC2034 # MUT_RUN is read by tests() in lib/testrun.sh
  ( w=${TEST_SLOTS:-0} a=${#TEST_SLOTSAT}; MUT_RUN=1; tests "$wt" test.fileCommand alone; x=$?; printf '%s\t%s\t%s\t%s\n' "$((${TEST_SLOTS:-0} - w))" "$x" "$TEST_RUN" "${TEST_SLOTSAT:a}" > "$wt.res" ) & tp=$!
  while kill -0 "$tp" 2>/dev/null; do
    if MUT_WHY=$(mutheld test); then taend "$tp"; wait "$tp" 2>/dev/null; MUT_RES=stopped; return; fi
    sleep 0.2
  done
  wait "$tp"; w='' x='' s='' a=''
  IFS=$'\t' read -r w x s a < "$wt.res" 2>/dev/null; [[ ! $w =~ ^[0-9]+$ ]] || TEST_SLOTS=$((${TEST_SLOTS:-0} + w))
  [[ ! $a =~ ^([0-9]+:[0-9]+\ )+$ ]] || TEST_SLOTSAT+=$a
  MUT_RES=noresult
  [[ $s =~ ^[0-9]+$ ]] && [[ $x =~ ^[0-9]+$ ]] || return 0
  if [ "$x" = 0 ]; then MUT_RES=survived; return 0; fi
  [ "$x" != 124 ] && [ "$x" != 126 ] && [ "$x" != 127 ] && [ "$x" -le 128 ] || return 0
  [ -f "$wt.test" ] || return 0
  mapfile -t ls < <(testlogs "$wt")
  [ ${#ls[@]} -gt 0 ] || return 0
  ! grep -q $'^TESTRUN cannotrun\t' "${ls[@]}" 2>/dev/null || return 0
  tf=$(testfails "$wt.test" "$x" test.fileCommand 2>/dev/null) || return 0
  ! jq -e --arg f "$f" '((.ownLimit // []) | index($f) | not)
    and ((.notRun // []) | index($f) | not)
    and any(.files[]; .file == $f and any(.cases[]; .name | test("\\S")))' <<<"$tf" >/dev/null || MUT_RES=killed
}
# One mutant <mutant> (an entry of a check's mutants) run in <worktree>: its source with the mutant's line in place of
# its own, the test file <file> run alone (mutone()), then the source restored from HEAD. MUT_RES is mutone()'s, or
# noresult when the source could not be written. Returns 1 (with MUT_WHY) when the source could not be restored from
# HEAD, so the caller aborts the check instead of running later mutants on a contaminated worktree.
mutapply() { # <worktree> <file> <mutant json>
  local s a n
  MUT_WHY=''
  s=$(jq -r .source <<<"$3"); a=$(jq -r .after <<<"$3"); n=$(jq -r .line <<<"$3")
  if git -C "$1" show "HEAD:$s" > "$1.mutsrc" 2>/dev/null \
    && MUT_AFTER=$a awk -v n="$n" 'NR == n { print ENVIRON["MUT_AFTER"]; next } { print }' "$1.mutsrc" > "$1/$s" 2>/dev/null; then
    rm -f "$1.mutsrc"
    mutone "$1" "$2"
  else
    rm -f "$1.mutsrc"
    MUT_RES=noresult
  fi
  if ! git -C "$1" show "HEAD:$s" > "$1.mutsrc" 2>/dev/null || ! cat "$1.mutsrc" > "$1/$s" 2>/dev/null; then
    rm -f "$1.mutsrc"
    MUT_WHY="the mutated source $s could not be restored from HEAD"
    return 1
  fi
  rm -f "$1.mutsrc"
}
mutrecs() { # every check's record, a JSON list
  local fs=()
  [ ! -d "$MUTS" ] || fs=("$MUTS"/*.json)
  [ -e "${fs[0]:-}" ] || { echo '[]'; return; }
  jq -cs 'map(objects)' "${fs[@]}" 2>/dev/null || echo '[]'
}
# 0 when <file> is a test file of main's <commit>: a tracked file whose own name has .test. or .spec. in it, or one the
# pack's own tests.patterns match (patterntest(), lib/issues.sh).
mutfile() { # <file> <main's commit>
  local f=$1
  [[ -n $2 && -n $f && $f != /* && /$f/ != */../* && /$f/ != */./* && $f != *$'\n'* ]] && { [[ ${f##*/} =~ \.(test|spec)\. ]] || patterntest "$f"; } \
    && [ "$(git -C "$MAIN" cat-file -t "$2:$f" 2>/dev/null)" = blob ]
}
# `conveyor.sh mutate <test file>`: one check of a test file of main, now, in this process; a check of it that
# stopped resumes. Refused (exit 2) for a path that is not a test file of main, or while another check runs.
# `conveyor.sh mutate ask <test file>...` starts the requested checks in the background.
mutate() { # <test file> | ask <test file>...
  [ "${1:-}" != ask ] || { shift; mutask "$@"; return; }
  local f=${1:-} sha rc
  sha=$(git -C "$MAIN" rev-parse -q --verify "refs/heads/$BRANCH^{commit}" 2>/dev/null)
  mutfile "$f" "$sha" || { echo "conveyor: $f is not a test file of $BRANCH; nothing checked" >&2; return 2; }
  mkdir -p "$MUTS" && { exec {MUTLOCK}>>"$MUTS/lock"; } 2>/dev/null || { echo "conveyor: the mutation checks' folder could not be made; nothing checked" >&2; return 1; }
  flock -n "$MUTLOCK" || { exec {MUTLOCK}>&-; echo "conveyor: a mutation check already runs; nothing checked" >&2; return 2; }
  mutrun "$f" "$sha"; rc=$?; exec {MUTLOCK}>&-
  return $rc
}
# The check of <file>, under the lock: the newest one of it that has not ended (stopped, or running when the engine
# running it was ended) resumes; else a new one, on main's <commit>. Prints its id and the state it is left in.
mutrun() { # <file> <main commit>
  local f=$1 sha=$2 r id wt out src=() seed i m n why pid=$BASHPID rc=0 claimed=''
  r=$(mutrecs | jq -c --arg f "$f" 'map(select(.file == $f and (.state == "stopped" or .state == "running"))) | max_by(.at) // empty')
  if [ -n "$r" ]; then
    id=$(jq -r .id <<<"$r"); sha=$(jq -r .sha <<<"$r")
  else
    id=$(od -An -N6 -tx1 /dev/urandom | tr -d ' \n')
    r=$(jq -cn --arg id "$id" --arg f "$f" --arg p "$REPO" --arg t "$(clock)" --arg h "$sha" '{id: $id, action: "mutate", file: $f, project: $p, at: $t, sha: $h,
      seed: null, state: "running", base: null, next: 0, mutants: [], tried: 0, killed: 0, survived: [], noresult: 0, notMutated: [], blobs: {}, end: null}')
  fi
  wt=$CARDS/mutate/$id
  r=$(jq -c --argjson p "$pid" 'del(.automatic) | .state = "running" | .pid = $p | .runs = ((.runs // 0) + 1) | del(.reason)' <<<"$r")
  taput "$MUTS/$id.json" "$r" || { echo "conveyor: the record of the mutation check could not be written; nothing checked" >&2; return 1; }
  if out=$({ tadrop "$wt"; rm -rf "$wt".*; mkdir -p "${wt%/*}" && git -C "$MAIN" worktree add -q --detach "$wt" "$sha" && deps "$wt"; } 2>&1 < /dev/null); then
    if [ "$(jq -r .seed <<<"$r")" = null ]; then
      mapfile -t src < <(mutsources "$wt" "$f")
      seed=$(( (RANDOM * 32768 + RANDOM) % 2147483646 + 1 ))
      if mutsample "$wt" "$seed" "${src[@]}"; then
        r=$(jq -c --argjson s "$seed" --argjson m "$MUT_LIST" --argjson n "$MUT_NOT" --slurpfile b <(git -C "$wt" ls-tree HEAD -- "$f" "${src[@]}" | jq -Rn '[inputs | capture("^\\S+ blob (?<b>\\S+)\t(?<p>.*)$") | {key: .p, value: .b}] | from_entries') \
          '. + {seed: $s, mutants: $m, notMutated: $n, blobs: $b[0]}' <<<"$r")
      else r=$(jq -c '.state = "failed" | .reason = "its mutants could not be made"' <<<"$r"); fi
    fi
  else r=$(jq -c --arg w "the copy of main it runs in could not be made: ${out:0:300}" '.state = "failed" | .reason = $w' <<<"$r"); fi
  while [ "$(jq -r .state <<<"$r")" = running ]; do
    i=$(jq -r .next <<<"$r"); n=$(jq -r '.mutants | length' <<<"$r")
    # Done once each mutant has a result; a check with no mutant needs no run.
    [ "$n" = 0 ] || { [ "$(jq -r .base <<<"$r")" != null ] && [ "$i" -ge "$n" ]; } && { r=$(jq -c '.state = "done"' <<<"$r"); break; }
    if why=$(mutheld); then r=$(jq -c --arg w "$why" '.state = "stopped" | .reason = $w' <<<"$r"); break; fi
    # A direct check stopped by a build must leave the Board request queued.
    if [ -z "$claimed" ]; then
      if ! mutunask "$f"; then
        r=$(jq -c '.state = "stopped" | .reason = "could not remove the file from the mutation queue"' <<<"$r")
        rc=1
        break
      fi
      claimed=1
    fi
    if [ "$(jq -r .base <<<"$r")" = null ]; then
      mutone "$wt" "$f"
      case $MUT_RES in
        stopped) r=$(jq -c --arg w "$MUT_WHY" '.state = "stopped" | .reason = $w' <<<"$r") ;;
        survived) r=$(jq -c '.base = "pass"' <<<"$r") ;;
        *) r=$(jq -c '.base = "fail" | .state = "failed" | .reason = "the test file does not pass with no mutant: its mutants would say nothing"' <<<"$r") ;;
      esac
    else
      m=$(jq -c ".mutants[$i]" <<<"$r")
      if ! mutapply "$wt" "$f" "$m"; then
        r=$(jq -c --arg w "$MUT_WHY" '.state = "failed" | .reason = $w' <<<"$r")
        rc=1
      else
        case $MUT_RES in
          stopped) r=$(jq -c --arg w "$MUT_WHY" '.state = "stopped" | .reason = $w' <<<"$r") ;;
          killed) r=$(jq -c '.next += 1 | .tried += 1 | .killed += 1' <<<"$r") ;;
          survived) r=$(jq -c --argjson m "$m" '.next += 1 | .tried += 1 | .survived += [$m]' <<<"$r") ;;
          *) r=$(jq -c '.next += 1 | .tried += 1 | .noresult += 1' <<<"$r") ;;
        esac
      fi
    fi
    taput "$MUTS/$id.json" "$r"
  done
  tadrop "$wt"; rm -rf "$wt".*
  r=$(jq -c --arg t "$(clock)" 'del(.pid) | if .state == "stopped" then . else .end = $t end' <<<"$r")
  taput "$MUTS/$id.json" "$r"
  # Setup failures and files without mutants end before the first run.
  if [ -z "$claimed" ] && jq -e '.end != null' <<<"$r" >/dev/null; then mutunask "$f" || return 1; fi
  echo "conveyor: mutation check $id of $f: $(jq -r '.state + (if .reason then ": " + .reason else "" end) + " (\(.tried) of \(.mutants | length) tried, \(.killed) killed, \(.survived | length) survived, \(.noresult) with no result)"' <<<"$r")"
  return "$rc"
}
# The Board reads the requested files from asked. Start the worker even without a loop.
mutask() { # <test file>...
  local sha f MUTASK
  [ $# -gt 0 ] || { echo "usage: conveyor.sh mutate ask <test file>..." >&2; return 2; }
  sha=$(git -C "$MAIN" rev-parse -q --verify "refs/heads/$BRANCH^{commit}" 2>/dev/null)
  for f in "$@"; do mutfile "$f" "$sha" || { echo "conveyor: $f is not a test file of $BRANCH; nothing asked" >&2; return 2; }; done
  mkdir -p "$MUTS" && { exec {MUTASK}>>"$MUTS/asked.lock"; } 2>/dev/null || { echo "conveyor: the mutation checks' folder could not be made; nothing asked" >&2; return 1; }
  flock "$MUTASK" && touch "$MUTS/asked" "$MUTS/lock" "$MUTS/asked.log" \
    && printf '%s\n' "$@" | awk '!seen[$0]++' - "$MUTS/asked" > "$MUTS/asked.new" && mv -f "$MUTS/asked.new" "$MUTS/asked" \
    || { exec {MUTASK}>&-; echo "conveyor: could not save the requested mutation checks" >&2; return 1; }
  exec {MUTASK}>&-
  mutstart || { echo "conveyor: mutation checks saved but the worker could not start" >&2; return 1; }
  echo "conveyor: requested mutation checks for $# file(s)."
}
# Claim the queue before forking so the Board and serve cannot start two workers.
mutstart() {
  local workerfd MUTLOCK MUTASK f sha
  [ -s "$MUTS/asked" ] || return 0
  exec {workerfd}>>"$MUTS/worker.lock" || return 1
  flock -n "$workerfd" || { exec {workerfd}>&-; return 0; }
  (
    trap '' HUP
    while :; do
      # Hand off to a new request atomically with its append, even without serve.
      if [ ! -s "$MUTS/asked" ]; then
        exec {MUTASK}>>"$MUTS/asked.lock" && flock "$MUTASK" || exit 1
        if [ ! -s "$MUTS/asked" ]; then flock -u "$workerfd"; exit; fi
        exec {MUTASK}>&-
      fi
      if mutheld >/dev/null; then sleep 1; continue; fi
      exec {MUTLOCK}>>"$MUTS/lock" || exit 1
      flock -n "$MUTLOCK" || { exec {MUTLOCK}>&-; sleep 1; continue; }
      # A direct check may have taken the file while we waited.
      if ! IFS= read -r f < "$MUTS/asked"; then exec {MUTLOCK}>&-; continue; fi
      sha=$(git -C "$MAIN" rev-parse --verify "refs/heads/$BRANCH^{commit}") || exit 1
      if mutfile "$f" "$sha"; then
        mutrun "$f" "$sha" || exit 1
      else
        echo "conveyor: $f is no longer a test file of $BRANCH" >&2
        mutunask "$f" || exit 1
      fi
      exec {MUTLOCK}>&-
    done
  ) 8>&- </dev/null >>"$MUTS/asked.log" 2>&1 &
  exec {workerfd}>&-
}
mutunask() { # <test file>: off the asked list
  local MUTASK
  [ -e "$MUTS/asked" ] || return 0
  exec {MUTASK}>>"$MUTS/asked.lock" || return 1
  flock "$MUTASK" && FILE="$1" awk '$0 != ENVIRON["FILE"]' "$MUTS/asked" > "$MUTS/asked.new" && mv -f "$MUTS/asked.new" "$MUTS/asked" \
    || { exec {MUTASK}>&-; echo "conveyor: cannot remove $1 from the requested mutation checks" >&2; return 1; }
  exec {MUTASK}>&-
}
