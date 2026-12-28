# SPDX-License-Identifier: Apache-2.0
# A repair needs its own pass, even when the failed run had no batch check base.
cardtestplan() {
  local kind
  deferred=''
  if [ "$n" = 0 ] && [ -e "$MAINRED" ]; then
    checkbase=$(redbase "$c") || return 1
    if capred "$c" "$n"; then return 0; fi
  fi
  if pushbatch card; then
    kind=$(unfencedkind "$issue") || return 1
    if [ "$kind" != release ]; then deferred=batch; fi
  fi
}
tfixroute() {
  tfixseen "$wt" && { go=next; return; }
  [ $? = 2 ] || { block "$c" "$n" "$wt" "fix: could not compare the test fix with its starting tree"; return; }
  # Keep the GO. The fix gave up the claim and removed the ready file.
  bugreproof "$c" "$n" "$wt" "$issue" test || return
  cardready; sx=$?; [ -z "$go" ] || return $sx
  go=end; away=''; claimflag test away; rc=$?; [ $rc != 2 ] || return; [ $rc != 0 ] || away=1
  go=again
}

# For a void run caused by a file's filter running no case (nocasewhy(), lib/zerotests.sh: <worktree>.noresult with no
# <worktree>.zerocase), records what the run passed (rerunlist()) so its changed/main lines do not force passed files
# to run again, keeps off lines (flaky and cache-off), and replaces every ok, fail and pass line of each file nocases()
# names with cases with a bare fail line (`fail<TAB><file>`) so the next try runs that file whole even when only its
# fail line puts it on the list (failsleft(), lib/testlist.sh).
# Rewrites <worktree>.rerun before logging so a failed write does not claim the file runs whole.
dropfilter() { # <card> <worktree> <exit>
  local z ch b t off='' f tmp
  [ "$3" -le 128 ] && [ -s "$2.noresult" ] && [ -s "$2.rerun" ] || return 0
  z=$(nocases "$2" | grep $'\t') || return 0
  ch=$(sed -n '1s/^change\t//p' "$2.rerun")
  b=$(sed -n 's/^base\t//p' "$2.rerun")
  t=$(sed -n 's/^tree\t//p' "$2.rerun")
  if [ -n "$ch" ] && [ -n "$b" ] && [ -n "$t" ] && f=$(testfails "$2.test" 0) && f=$(nopass "$2" "$f"); then
    off=$(grep $'^off\t' "$2.rerun" 2>/dev/null || :)
    if ! { rerunlist "$2" "$ch" "$f" "$b" "$t" && { [ -z "$off" ] || printf '%s\n' "$off" >> "$2.rerun"; }; }; then
      echo "conveyor: card $1: could not update $2.rerun to drop empty filters" >&2
      return 0
    fi
  fi
  tmp=$2.rerun.new
  if { awk -F'\t' 'FILENAME == ARGV[1] { if ($1 != "") f[$1] = 1; next }
      ($1 == "ok" || $1 == "fail" || $1 == "pass") && ($2 in f) { next } 1' \
      <(printf '%s\n' "$z") "$2.rerun"
    awk -F'\t' '$1 != "" && !s[$1]++ { print "fail\t" $1 }' <<<"$z"; } > "$tmp" && mv -f "$tmp" "$2.rerun"; then
    jq -Rr --arg card "$1" "$CASENAME$FILTERWHY"'split("\t") | "conveyor: card \($card): \(filterwhy), so \(.[0]) runs whole"' <<<"$z"
  else
    rm -f "$tmp"
    echo "conveyor: card $1: could not update $2.rerun to drop empty filters" >&2
  fi
}

testfixprompt() { # <card prompt> <worktree> <the test run's exit> [the failures json of testfails(), as cardfailed() read them] [<attempts key>] [<verdicts() json of the run>]
  local f='' file name line n
  # Each failing case with its file and the place it failed, first. A case's line ends with ` (at <file>:<line>: <text>)`
  # when the output gave a stack; a shell case gives none, so its place is the line of its t_<name>() in its file, or, in a
  # standalone test file with no such function, the first line that names the case as `[<name>]` or in quotes (where it
  # prints its FAIL, or hands its name to the check that does). A failed file that names no case has its own at. Then each file its own time limit stopped (testfails() ownLimit, with a first try's: ownfails(), lib/skiptests.sh) that no failed file names, as the output's end may not. Then the notes of failnotes() (lib/failat.sh: the whole output's path, each failure's values and own output, the verdicts, the files not run), which the output's end may have lost. Then the raw end of the output, under its own heading.
  while IFS=$'\037' read -r file name line; do
    [ -n "$file" ] || continue
    if [ -n "$name" ] && [[ $line != *" (at "* ]] && n=$(awk -v p="t_$name() {" -v q="[$name]" -v s="'$name'" -v d="\"$name\"" 'index($0, p) == 1 { print NR; t = 1; exit } !m && (index($0, q) || index($0, s) || index($0, d)) { m = NR } END { if (!t && m) print m }' "$2/$file" 2>/dev/null) && [ -n "$n" ]; then line+=" (at $file:$n)"; fi
    f+="- $file${line:+: $line}"$'\n'
  done < <([ -z "${4:-}" ] || jq -r '[.files[]?.file] as $l | ((.files[]? | .file as $f | if (.cases // []) != [] then .cases[] | [$f, (.name // ""), .line] elif .at then [$f, "", .at] else [$f, "", ""] end), (.ownLimit? | arrays | .[] | strings | select(IN($l[]) | not) | [., "", "went past its own time limit"])) | join("\u001f")' <<<"$4" 2>/dev/null)
  local lines=200 bytes=20000 raw
  # A bare file or command can be all testfails found without a runner log.
  if jq -e 'any(.files[]?; [.cases, .at, .fail, .output] | any(length > 0))' <<<"${4:-null}" >/dev/null; then
    lines=40
    bytes=4000
  fi
  if [ -n "$f" ]; then
    f=$'\n\n# The failing cases of the changed tests, each with its file and the place it failed, and each file that went past its own time limit:\n'"$f"
  fi
  # Drop the partial first line. The extra newline protects the first line when the whole tail fits.
  raw=$({ printf '\n'; tail -n "$lines" "$2.test"; } | tail -c "$((bytes + 1))" | tail -n +2 | tr -d '\000')
  printf '%s' "$(attemptsin "$1" "${5:-}")$f"$'\n\n'"$(failnotes "${4:-}" "${6:-}" "$2.test")"$'\n\n# The changed tests fail (exit '"$3"$'): fix that and nothing else. The end of the test output:\n'"$raw"
}
