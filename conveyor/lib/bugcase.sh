# SPDX-License-Identifier: Apache-2.0
# The parts of the bug-card check (lib/bugproof.sh bugproof()) that bind its proof to the cases that failed: which cases
# of a run on main's code failed with the bug's own error (bugcases()), which of them pass with the fix (bugpassed(),
# bugwith()), the worktree that run is made in (bugprep()), and the proof made again when a session changed a proved
# test (bugkeep(), bugmoved(), bugreproof()). Sourced by lib/bugproof.sh.

# The reason a bug card goes back to its build session, or is blocked, when no case that failed without the fix passes
# with it (bugwith(), bugproof.sh bugnamed()): a test that fails the same way with the fix does not prove it.
# shellcheck disable=SC2034 # read by bugproof.sh bugproof()'s callers, as BUGWHY
UNPASSED='the new tests that fail without the fix do not pass with it, so they do not prove it'

# jq defs of a run's output, read as its lines $o: upto(f), the lines before the first that f holds for; bugsec($o; $f),
# the lines of test file $f, from its `== <file>` line up to the next `== ` line or the runner's end line of another
# file, or all of $o when no line of it begins `== `: its own end line (`-- FAIL <file>`, or `-- FAIL <file> 7s` as a
# host's runner writes it) ends nothing, as a runner may print node's spec details of its failures after it;
# plugcases, of such lines, the cases the plugin test run (`claude plugin test`,
# .conveyor/test-changed.sh plugintest()) says passed and failed, as its `(pass) <name>` and `(fail) <name>` lines name
# them as n, a time at the end (` [1.2ms]`) taken off, with the whole line as l.
BUGSECJQ='def upto(f): (map(f) | index(true)) as $e | if $e == null then . else .[:$e] end;
  def bugsec($o; $f): if ($o | map(startswith("== ")) | any | not) then $o
    else [range($o | length) | select($o[.] == "== " + $f or ($o[.] | endswith("== " + $f)))
      | . as $s | $o[$s + 1:] | upto(startswith("== ") or ((capture("^-- (ok|FAIL|timeout|notrun) (?<e>.*)").e // null) as $e
        | $e != null and $e != $f and ($e | startswith($f + " ") | not)))[]] end;
  def plugcases: [.[] | . as $l | capture("^\\((?<r>pass|fail)\\) (?<n>.*\\S)") | .n |= sub(" \\[[0-9.]+ ?m?s\\]$"; "") | .l = $l];'
# The jq def casetext($o; $c): of a run's output lines $o, the failure output of case $c ({file, case, line}: case ""
# is the whole file, its lines bugsec(); line, the case's record line, " (at ...)" taken off), as bugcases() reads it
# below. casetexts($o; $c) is the text under each line of the case, not only the first: node's spec reporter prints a
# failed case's line twice, its failure details under the second copy (#2968: flaky.sh cardread() reads them). Needs
# BUGSECJQ, NAMEDJQ, FRAMEJQ, NODEMSGJQ, CUTJQ and TAPUNJQ (lib/failat.sh) before it.
# shellcheck disable=SC2034 # read by flaky.sh cardread()
CASETEXTJQ='def res: test("^\\s*((not )?ok\\b|[✔✖] |FAIL \\[)|^\\((pass|fail)\\) ");
  def endsat($k): [., tapun] | any(sub(" \\(at .*\\)$"; "") | contains($k) and (split($k) | last | test("^(\\s*(#.*|\\([0-9]+(\\.[0-9]+)?m?s\\)))?$")));
  def caselines($sec; $c): ($sec | length) as $len
    | [range($len) as $i | ($sec[$i] | sub("^\\s+"; "")) as $l
      | ([$sec[$i] | nodefail][0]) as $nc
      | (if $nc and ($sec[$i + 1] // "") != "" and ($sec[$i + 1] | nodemsgline([]; ($sec[$i + 1] | frame)))
         then $sec[$i + 1] | gsub("^\\s+|\\s+$"; "") | cut else "" end) as $nx
      | ($l | contains($c.case) or (tapun | contains($c.case))) as $n
      | ($l | sub(" \\(at .*\\)$"; "")) as $s
      | ($l | cut | sub(" \\(at .*\\)$"; "")) as $k
      | ($nx != "") as $j
      | [$n and ($s == $c.line or ($j and ($s + ": " + $nx) == $c.line)),
         $n and ($k == $c.line or ($j and ($k + ": " + $nx) == $c.line)),
         $n and ($l | endsat($c.case))]]
    | [(map(.[0]) | indices(true)), (map(.[1] and .[2]) | indices(true)), (map(.[1]) | indices(true))]
    | map(select(. != [])) | .[0] // [];
  def caseat($sec; $i): $sec[$i:] | .[:1] + (.[1:] | upto(res));
  def casetext($o; $c): bugsec($o; $c.file) as $sec
    | if $c.case == "" then $sec else caselines($sec; $c)[0] as $i | if $i == null then [] else caseat($sec; $i) end end;
  def casetexts($o; $c): bugsec($o; $c.file) as $sec
    | if $c.case == "" then $sec else [caselines($sec; $c)[] as $i | caseat($sec; $i)[]] end;'

# The record of a run (<run worktree>.test, its exit <exit>) that bugpassed() reads: testfails() (lib/testrun.sh) of it
# when its runner wrote logs (testlogs()), {} when they cannot be read; null when it wrote none, as such a run says no
# more than its exit. testfails() reads no case of the plugin test run, so its `(fail)` and `(pass)` lines (plugcases)
# are added here: a failed file of the run with no case named has each case a `(fail)` line names, and each case a
# `(pass)` line names, and no `(fail)` line, is a passing case of its file (okcases, or passcases when its file passed).
bugtf() { # <run worktree> <exit>
  local t
  [ -n "$(testlogs "$1")" ] || { echo null; return 0; }
  t=$(testfails "$1.test" "$2" 2>/dev/null | jq -ce objects 2>/dev/null) && [ -n "$t" ] || { echo '{}'; return 0; }
  { sed 's/\x1b\[[0-9;]*m//g' "$1.test" 2>/dev/null || :; } | tr -d '\000\r' | jq -cRn --argjson t "$t" "$BUGSECJQ"'
    [inputs] as $o
    | reduce ([$t.files[]?.file, ($t.passed // [])[], ($t.okcases // [])[].file] | unique[] | strings) as $f ($t;
        (bugsec($o; $f) | plugcases) as $pl | ([$pl[] | select(.r == "fail")] | unique_by(.n)) as $fl | [$fl[].n] as $no
        | ([$pl[] | select(.r == "pass") | .n] | unique - $no) as $ok
        | .files |= map(if .file == $f and (.cases // []) == [] and $no != [] then .cases = [$fl[] | {name: .n, line: .l}] else . end)
        | if $ok == [] then . elif IN((.passed // [])[]; $f) then .passcases = ((.passcases // []) + [{file: $f, cases: $ok}])
          else .okcases = ((.okcases // []) + [{file: $f, cases: $ok}]) end)' 2>/dev/null || echo '{}'
}

# The cases of <test file>... that failed in a run on main's code (<run worktree>, its exit <exit>), as a JSON array of
# {name, file, case}: case "" is the whole file. With the runner's logs, each case testfails() names failed under one
# of those files and a file that failed with no case named, not a file its clock stopped (<run worktree>.late: no
# failing test, bugproof.sh testfailed()); with no
# logs, each of those files, as the run says only its exit. When the issue gives the bug's own error (bugerror()), only
# the cases whose own failure output holds that text, exact in case, colour codes taken out: a case's, its failure line
# (of the lines that hold the case's whole name, as written or with TAP's `\#` and `\\` read: the first that, its indent
# taken off, is the line its record keeps, whole: a nested TAP case's is indented; with none, the first that is that
# line cut as testfails() cuts a line over 200 characters, CUTJQ in lib/failat.sh, and that has, after the case's name,
# only a TAP directive, a time or nothing, else the first so cut: two cases' lines can cut to the same text, and the
# first then gave its error to the other) and the lines under it up to the
# next result line of its file; a whole file's, its lines (bugsec()). So a case whose line begins another's, short or
# long, never takes that case's output, nor does a case whose record is another's line cut, and a case that fails for
# another reason is no proof because another case of the run printed the error. Prints [] for a run that passed or was
# given no file.
bugcases() { # <run worktree> <exit> <issue json> [<test file>...]
  local w=$1 rc=$2 is=$3 err tf u; shift 3
  { [ "$rc" != 0 ] && [ $# != 0 ]; } || { echo '[]'; return 0; }
  err=$(bugerror "$is"); tf=$(bugtf "$w" "$rc")
  u=$(jq -cn --argjson t "$tf" '$ARGS.positional as $g
    | if $t == null then [$g[] | {name: ., file: ., case: ""}]
      else [$t.files[]? | objects | select(.file as $f | IN($g[]; $f)) | .file as $f
          | if (.cases // []) == [] then {name: $f, file: $f, case: ""}
            else .cases[] | objects | {name: "\($f): \(.name)", file: $f, case: .name, line: ((.line // .name) | sub(" \\(at .*\\)$"; ""))} end]
        | unique_by([.file, .case]) end' --args "$@") \
    || { echo '[]'; return 0; }
  [ -n "$err" ] || { jq -c 'map(del(.line))' <<<"$u"; return 0; }
  { sed 's/\x1b\[[0-9;]*m//g' "$w.test" 2>/dev/null || :; } | tr -d '\000\r' | jq -cRn --argjson u "$u" --arg err "$err" \
    --arg rx "${FRAMERX:-}" --arg pyrx "${PYFRAMERX:-}" --arg wd "" --arg wdr "" "$NAMEDJQ$FRAMEJQ$NODEMSGJQ$BUGSECJQ$CUTJQ$TAPUNJQ$CASETEXTJQ"'
    [inputs] as $o
    | [$u[] | . as $c | casetext($o; $c) as $text
      | select($text | join("\n") | contains($err)) | del(.line)]' 2>/dev/null || echo '[]'
}

# Of <cases> (bugcases()' JSON), those that passed in the run with the fix whose record is <bugtf() of that run> and
# whose exit is <exit>, as a JSON array. With no logs (null), each when the run passed, else none. With them, a case
# passed when no failure of it is named (its file failed with it, or with no case named, timed out or was stopped) and
# its pass is: a whole file in the run's passed files; a named case among the passing cases of its file (okcases,
# passcases), never its file's exit alone: a runner that named the case as it failed names it as it passes, so a case
# the fix renamed, or one the run skipped (TAP's `ok N - <case> # SKIP`, which no passing case holds), is no proof.
bugpassed() { # <bugtf() of the run with the fix> <exit> <cases json>
  jq -c --argjson t "${1:-null}" --argjson rc "$2" 'if $t == null then (if $rc == 0 then . else [] end)
    else (($t.okcases // []) + ($t.passcases // [])) as $ok
    | map(. as $c | select(
        (any($t.files[]?; .file == $c.file and ($c.case == "" or (.cases // []) == [] or any(.cases[]?; .name == $c.case)))
          or $t.timeout.file? == $c.file or IN(($t.stopped? // [])[]; $c.file)) | not)
      | select(($c.case == "" and IN(($t.passed // [])[]; $c.file))
          or ($c.case != "" and any($ok[]; .file == $c.file and IN(.cases[]?; $c.case))))) end' <<<"$3" 2>/dev/null || echo '[]'
}

# The part of bugmain() (lib/bugproof.sh) after its run without the fix proved something (held): the test files of the
# cases that failed there (bugcases()) run again in bugproof()'s worktree (its mwt, at its sha) with the whole change
# staged, and the check holds only when one of those same cases passes there (bugpassed()). Then the files of the cases
# that pass, of those the run without the fix failed (bugfailed()), are kept (bugkeep()), and those of them that are test
# files (tf) locked (buglock()): a product file whose inline tests (ins) proved it holds the code a fix round must
# change, so it is kept alone, and a session that changes it has the proof run again (bugreproof()). Bug: the inline
# files were not kept, so a session could weaken their tests after the proof. A case
# that does not pass empties held, BUGWHY UNPASSED. A change that cannot be put on main's code, or a run that is
# stopped, sets stop (exit 2 of bugproof()). Appends the result to <worktree>.unfixed. Reads and sets bugproof()'s own
# locals (mwt, sha, held, stop, fs, tf).
# shellcheck disable=SC2154 # mwt, sha, fs and tf are bugproof()'s locals (lib/bugproof.sh), read by bash's dynamic scope
bugwith() { # <card> <worktree> <issue json> <exit of the run without the fix>
  local u p lk lt uf fx o tree bugcmd='' result whole
  BUGPASS=()
  u=$(bugcases "$mwt" "$4" "$3" "${fs[@]}"); mapfile -t lk < <(bugfailed "$mwt" "$4" "${#fs[@]}" "${fs[@]}")
  if [ "$u" = '[]' ]; then
    held='' BUGWHY=$UNFIXED; echo "No case of the files it was given failed there, so the run proves nothing." >> "$2.unfixed"; return 0
  fi
  if ! o=$(git -C "$mwt" reset -q --hard 2>&1 && rm -f "$mwt.rerun" && git -C "$2" diff --cached --binary --no-renames HEAD | git -C "$mwt" apply --index 2>&1); then
    held='' stop="the change could not be put on main's code at $sha, so its tests did not run with the fix: ${o:0:400}"; BUGWHY=$stop
    { printf '%s\n' "$stop"; cat "$2.unfixed"; } > "$2.unfixed.new" && mv "$2.unfixed.new" "$2.unfixed"; return 0
  fi
  mapfile -t uf < <(jq -r '[.[].file] | unique[]' <<<"$u")
  tree=$(git -C "$mwt" write-tree)
  scoped TEST_GIVEN "${#uf[@]}" bugrun "$mwt" "${uf[@]}"; fx=$?
  if [ -s "$mwt.stop" ]; then
    held='' stop=$(<"$mwt.stop"); BUGWHY=$stop
    { printf '%s\n' "$stop"; cat "$2.unfixed"; echo "The run with the fix was stopped there, so it proves nothing either way."; } > "$2.unfixed.new" && mv "$2.unfixed.new" "$2.unfixed"; return 0
  fi
  result=$(bugtf "$mwt" "$fx")
  p=$(bugpassed "$result" "$fx" "$u")
  { printf 'The same cases, run again on main'"'"'s code with the fix (exit %s):\n' "$fx"
    jq -r --argjson p "$p" '.[] | "- `\(.name)`: " + (if IN($p[]; .) then "passes with the fix" else "does not pass with the fix" end)' <<<"$u"
    if [ "$p" = '[]' ]; then echo "None of them passes with the fix: $UNPASSED."; echo 'The end of the run with the fix:'; echo '```'; tail -n 30 "$mwt.test" 2>/dev/null | tr -d '\000'; echo '```'; fi; } >> "$2.unfixed"
  [ "$p" != '[]' ] || { held='' BUGWHY=$UNPASSED; return 0; }
  mapfile -t lk < <(printf '%s\n' "${lk[@]}" | grep -xFf <(jq -r '.[].file' <<<"$p"))
  mapfile -t lt < <([ ${#tf[@]} = 0 ] || printf '%s\n' "${lk[@]}" | grep -xFf <(printf '%s\n' "${tf[@]}"))
  # Keep only proved files. A runner can log individual cases even when it ran the whole file.
  if [ "$fx" = 0 ] && [ -n "$tree" ] && [ -n "$bugcmd" ] && [ ! -s "$mwt.late" ] &&
    whole=$(nopass "$mwt" "$result" | jq -r --slurpfile run <(testrec "$mwt" 0 0) --argjson proved "$p" '
      $run[0] as $r | .passed[]? | . as $f | select(IN($proved[].file) and IN($r.ran[]?)
        and ($r.ranCases[$f] == null or IN($r.ranWhole[]?)))'); then
    [ -z "$whole" ] || BUGPASS=("$2" "$sha" "$tree" "$bugcmd" "$whole")
  fi
  buglock "$2" "${lt[@]}"; bugkeep "$2" "${lk[@]}"
}

# The worktree bugproof() runs its test files in without the fix (its mwt, at its sha), made anew: main's code at the
# card's commit with its deps (deps()), the change's test files (its ta, the arguments) staged, with main's test map given their
# entries (mapadd()), and each product file of its inline tests (ins, iks) with only its test lines changed
# (inlinesplit()). A try that fails is made once more from scratch (BUGPREPS tries in all): a worktree that git or
# deps() could not make once (a lock left by another git, a fetch of a dependency) is no proof either way. Prints the
# output of the last try and fails when none made it, so bugproof() blocks the card (exit 2) and never passes it.
BUGPREPS=2
# shellcheck disable=SC2154 # mwt, sha, ins and iks are bugproof()'s locals (lib/bugproof.sh), read by bash's dynamic scope
bugprep() { # <worktree> [<test file>...]
  local i o='' k ta=("${@:2}")
  for ((i = 1; i <= BUGPREPS; i++)); do
    o=$({ git worktree remove --force "$mwt" 2>/dev/null; rm -rf "$mwt" "$mwt".*; git worktree prune; mkdir -p "${mwt%/*}" \
      && git worktree add -q --detach "$mwt" "$sha" && deps "$mwt" \
      && { [ ${#ta[@]} = 0 ] || git -C "$1" diff --cached --binary --no-renames HEAD -- "${ta[@]/#/:(literal)}" | git -C "$mwt" apply --index; } \
      && { [ ${#ta[@]} = 0 ] || mapadd "$1" "$mwt"; } \
      && for k in "${!ins[@]}"; do
           mkdir -p "$(dirname "$mwt/${ins[k]}")" && inlinesplit "$1" "${ins[k]}" "${iks[k]}" > "$mwt/${ins[k]}" \
             && git -C "$mwt" add -- ":(literal)${ins[k]}" || exit 1
         done; } 2>&1 < /dev/null) && return 0
  done
  printf '%s' "$o"; return 1
}

# The proved test files of a card (the files bugwith() and bugnamed() lock, and the product files whose inline tests
# bugwith() proved), kept as <worktree>.bugproved, a line
# `<git blob hash>\t<file>` each, the file as the worktree holds it then. With no file, none is kept. bugmoved() reads it.
bugkeep() { # <worktree> [<test file>...]
  local w=$1 f; shift
  rm -f "$w.bugproved"; [ $# != 0 ] || return 0
  for f in "$@"; do printf '%s\t%s\n' "$(git -C "$w" hash-object -- "$f" 2>/dev/null)" "$f"; done > "$w.bugproved"
}
# Whether a proved test file (bugkeep()) is no longer as the proof ran it: a fix, test-fix or rebase session changed
# or deleted it (a finding at it unlocked it: bugunlock()). A line that cannot be read counts as changed. Fails when
# none changed or none is kept.
bugmoved() { # <worktree>
  local h f
  [ -s "$1.bugproved" ] || return 1
  while IFS=$'\t' read -r h f || [ -n "$h$f" ]; do
    [ -n "$f" ] && [ -f "$1/$f" ] && [ "$(git -C "$1" hash-object -- "$f" 2>/dev/null)" = "$h" ] || return 0
  done < "$1.bugproved"
  return 1
}
# Before each review and landing of a bug card (card.sh cardreview()): when a session changed a proved test file since
# its proof (bugmoved()), the bug-card check runs again on the change as it is now (bugproofed()), so a test weakened
# after its lock was lifted cannot reach the review or the landing on its old proof. When the check does not hold, the
# card is blocked (bugstep() again: no build session is left to send it to), its reason starting <step>, and it fails.
bugreproof() { # <card> <issue number> <worktree> <issue json> <step>
  local rc
  bugmoved "$3" || return 0
  bugproofed "$1" "$3" "$4"; rc=$?
  case $(bugstep "$rc" again) in
    '') return 0 ;;
    block) BLOCKCLASS='proof check' block "$1" "$2" "$3" "$5: $(<"$3.unfixed")" ;;
    *) BLOCKCLASS='proof check' block "$1" "$2" "$3" "$5: $BUGWHY"$'\n'"$(<"$3.unfixed")" ;;
  esac
  return 1
}
