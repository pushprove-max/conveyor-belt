# SPDX-License-Identifier: Apache-2.0
# The notes draft against the project's tests (sourced by commands/release-prep.sh): the tests a change of
# docs/releases/<version>.md selects run on the draft that release-prep keeps in the state folder (relnotes()), and a
# draft they fail on is rewritten from their output (relrewrite(), which relfix() uses for the style check's findings).
# The start of the prompt that has the model rewrite a draft the project's tests fail on (reltested()); the style
# (RELRULES), the end of the style rewrite's prompt (RELFIXEND), the project's release.notesStyle when set
# (RELSTYLEHEAD), the draft and the tests' output are added after it.
RELFIXTEST='The project'"'"'s tests fail on these release notes: their output is below the notes.
Rewrite the lines the tests refuse so that the tests pass, keep the meaning of each line, and keep every other line as
it is.'
# The notes draft <file> rewritten once by the model (<prompt>), given the draft and <findings> under the heading
# <heading>. A draft traced to its sources (reltrace(): given <raw>, its lines with their sources, and the trace's
# issues, commits and last tag) is rewritten from <raw>, and the rewrite is traced again before it is the draft, so a
# line the rewrite adds or changes is kept only when its sources support it, and the side file names the rewrite's
# lines; the answer is kept as "the <kind> rewrite" (relraw()). Prints the trace's words on the rewrite. Fails (1),
# with why on stdout, when the model gives no rewrite or it cannot be traced; (2) when the traced rewrite keeps no line
# with a source (a refusal, which a check may pass as it stands; the reason is its first line that is not a heading).
relrewrite() { # <prompt> <heading> <findings> <kind> <file> [<raw> <issues> <commit hashes> <last tag>]
  local p=$1$'\n\n# The notes\n\n' h=$'\n\n# '"$2"$'\n\n'"$3" k=$4 f=$5 why first; shift 5
  if [ $# = 0 ]; then
    why=$(relask "$p$(cat "$f")$h" "$f.fix") && mv "$f.fix" "$f" || { rm -f "$f.fix"; echo "$why"; return 1; }
    return 0
  fi
  why=$(relask "$p$(cat "$1")$h" "$1") && relraw "$f" "$1" "the $k rewrite" && first=$(grep -m 1 -vE '^[[:space:]]*(#.*)?$' "$1" | cut -c 1-200) \
    && why=$(reltrace "$1" "$f" "$2" "$3" "$4") || { echo "$why"; return 1; }
  jq -e 'length > 0' "${f%.md}.sources.json" > /dev/null || { echo "the model gave no notes in its $k rewrite: $first"; return 2; }
  printf '%s' "$why"
}
# The tests a change of docs/releases/<version>.md alone selects, as the card's Test step selects them with no
# test.cardSpine (listcmd(), lib/cardlist.sh), run on the draft <file>: in release-prep's worktree of <commit> ($CARDS/release/wt, which
# relsuite() makes again for the suite), the draft staged at that path, each file alone on a test slot, as the run
# before a push runs one (pushfile(), lib/pushrun.sh). Prints, of each file that fails, a "## <file>" line and the last
# 40 lines of its output, and fails (1). Fails (2), with why on stdout, when the worktree, the list or the test slots
# cannot be had. A change that selects no test passes.
reltests() { # <version> <commit> <file>
  # NOSPINE: test.cardSpine narrows a card's list, never this one (cardlist.sh listcmd()).
  # shellcheck disable=SC2034 # TEST_SPINE and NOSPINE are read by listcmd()
  local wt=$CARDS/release/wt p=docs/releases/$1.md f n out='' rc=0 LISTNONE='' TEST_FILES='' TEST_SPINE='' NOSPINE=1 # listcmd()'s, for this list alone
  rm -f "$wt.log" "$wt.stop" "$wt.test"
  if ! { pushwt "$wt" "$2" && mkdir -p "$wt/${p%/*}" && cp "$3" "$wt/$p" && git -C "$wt" add -- "$p"; }; then
    out="the worktree of ${2:0:12} with the draft as $p could not be made"; rc=2
  elif ! listcmd "$wt" 2> "$wt.test"; then
    out=$(cat "$wt.stop" "$wt.test" 2>/dev/null); out="the list of $p's own test files could not be made: ${out:0:1000}"; rc=2
  elif [ -n "$LISTNONE" ]; then :
  elif ! slot_pool; then out="no test slot could be had to run the test files of $p"; rc=2
  else
    [ -n "$SLOT_HOME" ] || until slot_try || slot_wait; do :; done
    while IFS= read -r f; do
      [ -n "$f" ] || continue
      n=0; [ ! -f "$wt.log" ] || n=$(wc -l < "$wt.log") || n=0
      pushfile "$wt" "$f" || { rc=1; out+="## $f"$'\n'"$(tail -n "+$((n + 2))" "$wt.log" 2>/dev/null | tail -n 40)"$'\n'; }
    done <<<"$TEST_FILES"
    [ -n "$SLOT_HOME" ] || slot_free
  fi
  pushwt "$wt"; rm -f "$wt.log" "$wt.stop" "$wt.test" "$wt.testlist"
  printf '%s' "$out"; return $rc
}
# The draft <file> tested on <commit> (reltests()) and, while a test fails on it, rewritten from the tests' output
# (relrewrite() with RELFIXTEST and release.notesStyle when set; a draft traced to its sources, given <raw> and the
# rest as relfix() is, is traced again), re-checked by the style check (relnotesck() on <commit>), and tested again:
# at most 2 rewrites. A draft the style check refuses before any rewrite (exit 1) is not tested: it is kept with the
# check's findings for the owner to edit, and `release` refuses it until it keeps to the style. Prints the trace's
# words on each rewrite. Fails, with why on stdout, when a rewrite breaks the style check or the style check errors,
# when a test still fails after the second rewrite (then the tests' output, which the run's record keeps as its reasons
# and the Foreman's wake message gives), when a rewrite cannot be made or keeps no line with a source, and when the
# tests cannot be run.
reltested() { # <version> <commit> <file> [<raw> <issues> <commit hashes> <last tag>]
  local v=$1 c=$2 out rc r=0 why t='' s=''; shift 2
  out=$(relnotesck "$c" "$1" 2>&1); rc=$?
  [ $rc = 0 ] || { [ $rc = 1 ] && return 0; echo "$out"; return 1; }
  while :; do
    out=$(reltests "$v" "$c" "$1"); rc=$?
    [ $rc != 0 ] || break
    [ $rc = 1 ] || { echo "the draft could not be tested: $out"; return 1; }
    [ $r -lt 2 ] || { printf 'the draft still fails the tests of docs/releases/%s.md after 2 rewrites:\n%s' "$v" "$out"; return 1; }
    r=$((r + 1))
    [ "$r" != 1 ] || s=$(relstyle "$c") || { echo "$s"; return 1; }
    why=$(relrewrite "$RELFIXTEST"$'\n'"$RELRULES"$'\n'"$RELFIXEND${s:+$RELSTYLEHEAD$s}" 'The output of the tests that fail' "$out" test "$@"); rc=$?
    [ $rc = 0 ] || { [ $rc = 2 ] || why="the draft could not be rewritten to pass its tests: $why"; echo "$why"; return 1; }
    t+=$why
    out=$(relnotesck "$c" "$1" 2>&1); rc=$?
    [ $rc = 0 ] || {
      [ $rc = 1 ] && printf 'the draft broke the release notes style after rewrite %d:\n%s' "$r" "$out" \
        || printf 'the release notes style could not be checked after rewrite %d: %s' "$r" "$out"
      return 1
    }
  done
  printf '%s' "$t"
}
