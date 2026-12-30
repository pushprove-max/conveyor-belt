# SPDX-License-Identifier: Apache-2.0
# Both a tested card and a card still waiting for tests must check changes on main.
checkfit() { # <worktree> <old head> <new head> <command>
  local path triggers trigger
  packget test.triggers triggers || return 1
  triggers=$(jq -r '.[]' <<<"${triggers:-[]}") || return 1
  while IFS= read -r -d '' path; do
    [[ -n $path && $path != .conveyor/* && $4 != *"$path"* ]] || return 1
    while IFS= read -r trigger; do
      [ "$path" != "$trigger" ] || return 1
    done <<<"$triggers"
  done < <(git -C "$1" diff --name-only --no-renames -z "$2" "$3" -- || printf '\0')
}

# Command substitution would lose TREECHECKAS before the next cardtest.
cardcheck() { # <worktree> [post base] (sets out)
  local log status
  if [ -n "${2:-}" ]; then local -x CONVEYOR_CHECKS_BASE=$2; fi
  log=$(mktemp) || { out="the engine could not open a log for the checks"; return 2; }
  treecheck "$1" > "$log"; status=$?
  out=$(<"$log")
  rm -f "$log"
  return "$status"
}

# The project's checks (test.checkCommand) run at the Test step. Keep the result for
# the tree they ran on, in <worktree>.checks/<key>.out and .rc, the key being HEAD and the tree of the worktree's
# tracked and untracked files (git add -A in a copy of its index, so the card's own index is not touched).
# Exit 0 on success, 1 with the command and output on failure,
# 2 when the engine cannot run or keep the checks. Keep up to 20000 characters per attempt.
treecheck() { # <worktree> [cached: lookup only | post: report a stopped command]
  local cc k h t r='' out d=$1.checks priority=() lf first='' why='' line failures='' mixed=''
  packget test.checkCommand cc 2>/dev/null || { out=$(packok 2>&1 >/dev/null); echo "the project pack's test.checkCommand could not be read${out:+: $out}"; return 2; }
  [ -n "$cc" ] || return 0
  h=$(git -C "$1" rev-parse HEAD 2>/dev/null) || { echo "the worktree's commit could not be read for the checks"; return 2; }
  t=$(treeof "$1") || { echo "the worktree's tree could not be read for the checks"; return 2; }
  k=$d/$h-$t
  local normal=''
  [[ -z ${2:-} && -z ${CONVEYOR_CHECKS_BASE:-} && ! -e $1.whole ]] && normal=1
  if [[ -s $k.rc && -f $k.out ]]; then r=$(<"$k.rc"); fi
  # An exact failure still goes to the fix session without spending another retry.
  if [ "${2:-}" = cached ]; then
    [ -n "$r" ] || return 0
  elif [[ -z $normal || $r != 1 ]]; then
    r=''
    local hash patch='' prev='' old tree prior cmd fit=''
    hash=$(git hash-object --stdin <<<"$cc") || { echo "the check command could not be hashed"; return 2; }
    # cardpatch covers only the index. Never carry unstaged changes across a fit.
    if [[ -n $normal && $t == "$(git -C "$1" write-tree)" ]] && declare -F cardpatch >/dev/null; then
      patch=$(cardpatch "$1") || { echo "the card's patch could not be read for the checks"; return 2; }
    fi
    if [[ -n $normal && ${TREECHECKAS:-} == "$1"$'\t'* && -f $d/pass && ! -L $d/pass ]]; then
      prev=${TREECHECKAS#"$1"$'\t'}
      IFS=$'\t' read -r old tree prior cmd <<<"$prev"
      if [[ $cmd == "$hash" && $prior == "${patch:--}" && -f $d/$old-$tree.out &&
            -s $d/$old-$tree.rc && $(<"$d/$old-$tree.rc") == 0 ]] &&
          cmp -s "$d/pass" <(printf '%s\n' "$prev"); then
        if [[ $old == "$h" && $tree == "$t" ]]; then return 0; fi
        if [[ $old != "$h" && -n $patch ]] && checkfit "$1" "$old" "$h" "$cc"; then
          cp "$d/$old-$tree.out" "$k.out" && : > "$k.fit" && echo 0 > "$k.rc" ||
            { echo "the result of the checks could not be kept in $d"; return 2; }
          r=0; fit=1
        fi
      fi
    fi
    TREECHECKAS=''
    if [ -z "$r" ]; then
      p_nice priority
      declare -F loadfactor >/dev/null || . "${BASH_SOURCE[0]%/*}/loadfactor.sh" || return 2
      lf=$(loadfactor) || { echo "the load factor for the checks could not be read"; return 2; }
      out=$(cd "$1" && unset CONVEYOR_STDB_SOCK && CONVEYOR_LOAD_FACTOR=$lf "${priority[@]}" bash -c "$cc" 2>&1 < /dev/null 8>&-); r=$?
      if [ "$r" != 0 ]; then
        while IFS= read -r line; do
          [[ $line == 'FAIL '* ]] || continue
          failures+=${failures:+; }$line
          [[ $line =~ timed\ out\ after|TimeoutExpired|not\ true\ after\ [0-9]+([.][0-9]+)?\ s ]] || mixed=1
        done <<<"$out"
        if [[ $r == 124 || ( -n $failures && -z $mixed ) ]]; then
          why="The checks ran again: ${failures:-exit 124}"
          first=${out:0:20000}$'\n'$why$'\n'
          out=$(cd "$1" && unset CONVEYOR_STDB_SOCK && CONVEYOR_LOAD_FACTOR=$lf bash -c "$cc" 2>&1 < /dev/null 8>&-); r=$?
        fi
      fi
      out=$first${out:0:20000}
      if [ "${2:-}" = post ] && [ "$r" -ge 126 ]; then echo "test.checkCommand stopped (exit $r): $out"; return 2; fi
      [ $r = 0 ] || r=1
      # Keep each recovery once, on the cache miss.
      mkdir -p "$d" && printf '%s\n' "$out" > "$k.out" && rm -f "$k.fit" &&
        { [ "$r" != 0 ] || [ -z "$why" ] || printf '%s\n' "$why" >> "$d/retries"; } &&
        echo $r > "$k.rc" || { echo "the result of the checks could not be kept in $d"; return 2; }
    fi
    if [[ $r == 0 && -n $normal ]]; then
      printf -v prev '%s\t%s\t%s\t%s' "$h" "$t" "${patch:--}" "$hash"
      local marker
      marker=$(mktemp "$d/pass.XXXXXXXX") && printf '%s\n' "$prev" > "$marker" && mv -f "$marker" "$d/pass" ||
        { echo "the checks could not keep $d/pass"; return 2; }
      TREECHECKAS=$1$'\t'$prev
    fi
  fi
  [ "$r" = 0 ] && return 0
  printf 'The checks failed (test.checkCommand: %s):\n%s\n' "$cc" "$(<"$k.out")"; return 1
}
# The kept results of the checks, put in a run's test log folder (CONVEYOR_TEST_LOG) as checks/<commit>-<tree>.out
# and .rc (tests()): a test command that runs the same checks can reuse the result for its tree. A copy that fails
# leaves the run without them; it never fails.
checkskept() { [ ! -d "$1.checks" ] || cp -R "$1.checks" "$1.testlog/checks" 2>/dev/null || :; } # <worktree>
# Take files off TEST_FILES that test.checkCommand already passed (`-- ok <file>`) on this exact commit, tree and
# command, without adding them to the test cache or .rerun so no other card or later step reuses the pass.
# A result copied by checkfit() from an earlier commit (<key>.fit) is not trusted here.
# Sets chkpass and cpw (tests() locals) and writes <worktree>.testlog/checks-passed for testrec() and passlist().
checkspass() { # <worktree>
  local cc d=$1.checks h tr hash old tree prior cmd
  [ -z "${mw:-}" ] && [ -f "$d/pass" ] && [ ! -L "$d/pass" ] || return 0
  packget test.checkCommand cc 2>/dev/null && [ -n "$cc" ] || return 0
  h=${b:-$(git -C "$1" rev-parse HEAD 2>/dev/null)} || return 0
  tr=$(treeof "$1" 2>/dev/null) || return 0
  hash=$(git hash-object --stdin <<<"$cc" 2>/dev/null) || return 0
  IFS=$'\t' read -r old tree prior cmd < "$d/pass" || return 0
  [[ $old == "$h" && $tree == "$tr" && $cmd == "$hash" ]] || return 0
  [[ ! -e $d/$h-$tr.fit && -f $d/$h-$tr.rc && ! -L $d/$h-$tr.rc && $(<"$d/$h-$tr.rc") == 0 && -f $d/$h-$tr.out && ! -L $d/$h-$tr.out ]] || return 0
  chkpass=$(awk 'NR == FNR { if ($0 != "") want[$0] = 1; next }
    { sub(/\r$/, "") }
    /^-- ok / { f = substr($0, 7); if ((f in want) && !seen[f]++) print f }' \
    <(printf '%s\n' "$TEST_FILES") "$d/$h-$tr.out") || return 0
  [ -n "$chkpass" ] || return 0
  TEST_FILES=$(awk 'NR == FNR { skip[$0] = 1; next } $0 != "" && !($0 in skip)' \
    <(printf '%s\n' "$chkpass") <(printf '%s\n' "$TEST_FILES"))
  cpw=$(awk '{ printf "TESTRUN why\t%s\tpassed in the checks\n", $0 }' <<<"$chkpass")
  printf '%s\n' "$cpw" > "$1.testlog/checks-passed" || return 1
}
