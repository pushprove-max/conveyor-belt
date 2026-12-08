# SPDX-License-Identifier: Apache-2.0
# The hidden test files of an issue: test files written apart from the card's builder (docs/cards.md, Tests). The
# store's one writer is `conveyor.sh hidden put` (commands/hidden.sh); its one reader is the Test step (hiddentest(),
# from cardlanding(), lib/cardland.sh), which runs them in a worktree of its own, so the builder's worktree gets none of
# them and the fixer is told only what each failed file checks (hiddenfailed()). Its marks on the card: seen, after a
# session (hiddenseen(), from session(), lib/session.sh), and landedDiffers, at landing (hiddenlanded(), from landone(),
# lib/claim.sh). Sourced by lib/cardland.sh, lib/session.sh and commands/hidden.sh.
# shellcheck disable=SC2154,SC2034 # hiddenfailed() reads and sets card()'s locals (c, n, wt, issue, br, sprompt, sec,
# tfix, fixed, lintfixed, go), as cardfailed() does (lib/cardland.sh); HIDDENREC, HIDDENFAIL and HIDDENWHY are read there
HIDDEN=$ST/hidden # the store, one folder an issue: hidden.json, files/<path>, runs/<card>.log (the Test step's output)
# The fixer's whole text for one failed hidden file, its says after it: no path, no test name and no output.
HIDDENFIXLINE='A hidden test failed. It checks: '

# Whether <path> is a path inside the repository: relative, of printable ASCII, with no empty, . or .. part, and not
# under .git. put refuses any other path, and the Test step refuses a stored entry with one.
hiddenpath() { # <path>
  [[ -n $1 && $1 != /* && /$1/ != */../* && /$1/ != */./* && /$1/ != *//* && $1 != *$'\n'* && /$1/ != /.git/* ]] \
    && [ -z "$(printf '%s' "$1" | LC_ALL=C tr -d ' -~')" ]
}
# The first part of <path> (a folder or the file itself) that is a link in <worktree>, as deps() makes node_modules a
# link to the main checkout's: a file copied there is written outside the worktree. Fails when there is none.
hiddenlinked() { # <worktree> <path>
  local q=$1 c parts=(); IFS=/ read -ra parts <<<"$2"
  for c in "${parts[@]}"; do q=$q/$c; [ ! -L "$q" ] || { printf '%s\n' "${q#"$1"/}"; return 0; }; done
  return 1
}
# One run of <worktree>/<path> through the pack's test.fileCommand alone, as `tests run` runs a file (suiterun(),
# lib/suiterecord.sh), each run's files (<worktree>.*) new. Sets hr_rc to its exit and hr_out to the file's output in
# its log (the lines from `== <path>` to its end line); when it gave no result (voidrun(), lib/testrun.sh: no command
# ran, a signal, logs that name no test), sets hr_why to why and fails.
hiddenone() { # <worktree> <path>
  local o l=()
  hr_out=''; rm -rf "$1".*; printf 'fail\t%s\n' "$2" > "$1.rerun"
  TEST_RUN=''; tests "$1" test.fileCommand alone > /dev/null 2>&1; hr_rc=$?
  mapfile -t l < <(testlogs "$1")
  [ ${#l[@]} = 0 ] || hr_out=$(awk -v p="$2" 'on && ($0 == "-- FAIL " p || $0 == "-- ok " p) { exit } on { print } $0 == "== " p { on = 1 }' "${l[@]}")
  if [ -z "$TEST_RUN" ]; then hr_why="it did not run: $(tail -n 3 "$1.test" 2>/dev/null | tr '\n' ' ')"; return 1; fi
  ! o=$(voidrun "$1" "$hr_rc") || { hr_why="its run gave no result: $o"; return 1; }
}
# The entries of the hidden.json in <store folder> (an issue's folder of the store, or hiddentest()'s copy of it),
# printed as its JSON array files. The reader of a gate: it takes only {files: [{path, says, sha256}]} with each path
# one hiddenpath() takes, each says a text of one line that is not blank, and each sha256 the one of the stored file
# files/<path>. Any other shape fails, printing the entry (its number in files, from 1) and why.
hiddenentries() { # <store folder>
  local d=$1 j o i=0 p h
  j=$(jq -ce 'select(type == "object" and (.files | type) == "array") | .files' "$d/hidden.json" 2>/dev/null) \
    || { echo "hidden.json is not {files: [...]}"; return 1; }
  o=$(jq -r 'to_entries[] | "entry \(.key + 1)" as $e | .value
    | if type != "object" then "\($e) is not an object"
      elif (.path | type) != "string" then "\($e) has no path text"
      elif (.says | type) != "string" or (.says | test("\\A\\s*\\z")) or (.says | contains("\n")) then "\($e) has no says of one line"
      elif (.sha256 | type) != "string" then "\($e) has no sha256 text" else empty end' <<<"$j" | head -n 1)
  [ -z "$o" ] || { echo "$o"; return 1; }
  while IFS= read -r p; do
    i=$((i + 1))
    hiddenpath "$p" || { echo "entry $i has a path that is not one inside the repository"; return 1; }
    [ -f "$d/files/$p" ] && [ ! -L "$d/files/$p" ] && h=$(p_sha256 < "$d/files/$p") || { echo "entry $i has no stored file"; return 1; }
    [ "$h" = "$(jq -r --argjson i "$((i - 1))" '.[$i].sha256' <<<"$j")" ] || { echo "entry $i: the stored file is not the one its sha256 names"; return 1; }
  done < <(jq -r '.[].path' <<<"$j")
  printf '%s\n' "$j"
}
# The Test step's run of the hidden test files of the card's issue (cardlanding(), lib/cardland.sh), once its own tests
# passed, by any way (its own run, the repair lane, redelse()). Nothing, exit 0, for issue 0, an issue with no hidden.json or with no entry in it, and a split part
# (sliceparent(), lib/paths.sh): no part runs them. Else it makes the card's commit (its staged change on its HEAD, as
# checks() makes it, lib/donewhen.sh) and that change's `git patch-id --stable`, a worktree of that commit of its own
# ($CARDS/hiddenrun/<card>.<random>, with deps(), removed at the end), puts each stored file at its path there, and
# runs each through hiddenone() in a subshell, so the Test step's TEST_* values that the card's test line reads stay
# those of its own run. The full output of each run is added to $HIDDEN/<issue>/runs/<card>.log. Sets HIDDENREC to
# {commit, patchId, files: [{path, rc, seconds}], pass, seen} (seen: hiddenseen() marked the card). Exit 1 when a file failed: HIDDENFAIL is then a line
# HIDDENFIXLINE<says> for each failed file, and HIDDENSIG the failures for testsig() (lib/attempts.sh): {files: [{file:
# <path>, fail: "exit <rc>", output: "<the stored file's sha256> <the sha256 of its output>"}]}, so a file that put
# replaced is a new failure, whatever it prints. Exit 2 when the list is refused (hiddenentries()), the worktree could
# not be made, a path is through a link there, a run gave no result or its output could not be kept in the log:
# HIDDENWHY says why, with no path and no output.
hiddentest() { # <card> <issue number> <worktree> <issue json>
  local d=$HIDDEN/$2 j o i p r s ps=() base head pid hwt snap log why='' rec='[]' fail='' sig='[]'
  HIDDENREC='' HIDDENFAIL='' HIDDENWHY='' HIDDENSIG=''
  [[ $2 =~ ^[1-9][0-9]*$ ]] && [ -e "$d/hidden.json" ] || return 0
  [ -z "$(sliceparent "$4")" ] || return 0
  hwt=$CARDS/hiddenrun/$1.$(od -An -N6 -tx1 /dev/urandom | tr -d ' \n') log=$d/runs/$1.log
  # put may change the store while the files run: the run reads one copy of it (snap, which hiddenone()'s <worktree>.*
  # does not match), so each file it runs is the one whose sha256 it checked and whose says it gives the fixer. The
  # copy is made under the store's lock, which put holds from its file's write to its hidden.json's, so no copy has
  # the one of a put and not the other.
  snap=$hwt-store
  if ! mkdir -p "$snap" || ! ( flock 9 && cp -- "$d/hidden.json" "$snap/" && { [ ! -e "$d/files" ] || cp -R -- "$d/files" "$snap/"; } ) 2>/dev/null 9>>"$HIDDEN/.lock"; then
    rm -rf "$snap"; HIDDENWHY="the issue's hidden test files could not be read"; return 2
  fi
  j=$(hiddenentries "$snap") || { rm -rf "$snap"; HIDDENWHY="the issue's list of hidden test files is refused: $j"; return 2; }
  mapfile -t ps < <(jq -r '.[].path' <<<"$j"); [ ${#ps[@]} != 0 ] || { rm -rf "$snap"; return 0; }
  base=$(git -C "$3" rev-parse -q --verify HEAD 2>&1) && head=$(cd "$3" && git commit-tree "$(git write-tree)" -p "$base" -m "conveyor hidden tests" 2>&1) \
    && pid=$(git -C "$3" diff "$base" "$head" | git -C "$3" patch-id --stable 2>&1) \
    || { rm -rf "$snap"; HIDDENWHY="the card's change could not be made a commit for its hidden tests: ${pid:-${head:-$base}}"; return 2; }
  pid=${pid%% *}
  mkdir -p "${d}/runs" && printf '=== %s: card %s, commit %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$1" "$head" >> "$log" \
    || { rm -rf "$snap"; HIDDENWHY="the log of the issue's hidden test runs could not be written"; return 2; }
  if ! o=$({ git -C "$MAIN" worktree add -q --detach "$hwt" "$head" && deps "$hwt"; } 2>&1 < /dev/null); then
    tadrop "$hwt"; rm -rf "$hwt".* "$snap"; HIDDENWHY="the copy of the card's commit to run its hidden tests in could not be made: ${o:0:300}"; return 2
  fi
  for i in "${!ps[@]}"; do
    p=${ps[i]}
    if hiddenlinked "$hwt" "$p" > /dev/null; then why="entry $((i + 1)) is in a folder that is a link in the copy of the card's commit"; break; fi
    { mkdir -p "$(dirname "$hwt/$p")" && cp -- "$snap/files/$p" "$hwt/$p"; } 2> /dev/null || { why="entry $((i + 1)) could not be put in the copy of the card's commit"; break; }
    s=$SECONDS
    # Each failed file's output, without the run's own worktree path, goes to <worktree>.hout as a digest for HIDDENSIG.
    o=$(if hiddenone "$hwt" "$p"; then echo "$hr_rc"; printf '%s' "${hr_out//"$hwt"/}" | p_sha256 > "$hwt.hout"; else echo "no result: $hr_why" > "$hwt.why"; fi)
    # A run whose output is not kept whole in the log has no result the step can stand on, a pass too.
    ( printf -- '--- %s\n' "$p" && for t in "$hwt.test" "$hwt.why"; do [ ! -e "$t" ] || cat -- "$t" || exit 1; done \
      && printf -- '--- %s: exit %s\n' "$p" "${o:-none}" ) 2>/dev/null >> "$log" \
      || { why="the output of entry $((i + 1)) could not be kept in the log of the issue's hidden test runs"; break; }
    [[ $o =~ ^[0-9]+$ ]] || { why="entry $((i + 1)) gave no result: its log is kept with the issue's hidden test files"; break; }
    rec=$(jq -c --arg p "$p" --argjson r "$o" --argjson s "$((SECONDS - s))" '. + [{path: $p, rc: $r, seconds: $s}]' <<<"$rec")
    [ "$o" = 0 ] && continue
    fail+=$HIDDENFIXLINE$(jq -r --argjson i "$i" '.[$i].says' <<<"$j")$'\n'
    sig=$(jq -c --argjson i "$i" --arg p "$p" --arg r "$o" --arg h "$(cat "$hwt.hout" 2>/dev/null)" --argjson e "$j" \
      '. + [{file: $p, fail: "exit \($r)", output: "\($e[$i].sha256) \($h)"}]' <<<"$sig")
  done
  tadrop "$hwt"; rm -rf "$hwt".* "$snap"
  [ -z "$why" ] || { HIDDENWHY="a hidden test file of the issue could not run: $why"; return 2; }
  r=true; [ -z "$fail" ] || r=false
  s=false; [ ! -e "$3.hiddenseen" ] || s=true # hiddenseen(): a build or fix session of the card named the store's folder
  HIDDENREC=$(jq -cn --arg c "$head" --arg p "$pid" --argjson f "$rec" --argjson ok "$r" --argjson s "$s" '{commit: $c, patchId: (if $p == "" then null else $p end), files: $f, pass: $ok, seen: $s}')
  [ -z "$fail" ] || { HIDDENFAIL=${fail%$'\n'} HIDDENSIG=$(jq -c '{files: .}' <<<"$sig"); return 1; }
}
# A passing test line's fields (on jq's input) with the hidden run's record (HIDDENREC) when the step ran one.
hiddenmark() { jq -c --argjson h "${HIDDENREC:-null}" 'if $h == null then . else . + {hidden: $h} end'; }
# After a build or fix session (session(), lib/session.sh): when the session's kept output (<worktree>.out, and the
# earlier tries' <worktree>.out.first*) names the store's folder of the card's issue, the text hidden/<issue>/, it marks
# the card (<worktree>.hiddenseen), and each later hidden record of the card has seen true (hiddentest(), and a
# blocked line's through hiddenblocked()). The pilot
# only marks the read: it blocks nothing.
hiddenseen() { # <worktree> <issue number> <step>
  local o
  case $3 in build | fix) ;; *) return 0 ;; esac
  [[ $2 =~ ^[1-9][0-9]*$ ]] || return 0
  for o in "$1.out" "$1.out.first" "$1.out.first-"*; do
    [ -f "$o" ] && grep -qF -- "hidden/$2/" "$o" 2>/dev/null && { : > "$1.hiddenseen"; return 0; }
  done
  return 0
}
# For a card's blocked line (block(), lib/push.sh): when a session marked the card (<worktree>.hiddenseen) and the
# card's last hidden record (its last line with hidden) has seen not true, that record with seen true, so a card that
# blocks before its next Test step (a fix session that named the store, then failed) keeps the mark. Else null.
hiddenblocked() { # <card> <worktree>
  local h
  [ -e "$2.hiddenseen" ] && h=$(stdb ask card "$1" 2>/dev/null | jq -cn --arg c "$1" '[inputs | objects | select(.card == $c and (.hidden | type) == "object") | .hidden]
    | last | if type == "object" and .seen != true then . + {seen: true} else null end' 2>/dev/null) && [ -n "$h" ] || h=null
  printf '%s\n' "$h"
}
# The landed line's fields (on jq's input) with landedDiffers true when the card's last hidden record (its last line
# with hidden, in the card records) has a patchId that is not the `git patch-id --stable` of the change that lands
# (<base> to <sha>), made as hiddentest() makes it: a rebase that leaves the change as it was keeps its patch-id. A card
# with no hidden record, or whose records or diff cannot be read, gets no field.
hiddenlanded() { # <card> <base> <sha>
  local x h p
  x=$(cat)
  h=$(stdb ask card "$1" 2>/dev/null | jq -rn --arg c "$1" '[inputs | objects | select(.card == $c and (.hidden | type) == "object") | .hidden]
    | last | select(.) | .patchId | strings' 2>/dev/null) && [ -n "$h" ] \
    && p=$(git diff "$2" "$3" | git patch-id --stable) && [ "${p%% *}" != "$h" ] || { printf '%s\n' "$x"; return 0; }
  jq -c '. + {landedDiffers: true}' <<<"$x"
}
# A Test step whose hidden test files failed (hiddentest() exit 1, HIDDENFAIL), as cardfailed() takes a failed run of
# the card's changed tests (lib/cardland.sh): its test line (result fail, with the hidden record), then a block once
# the card had its TESTFIXES test-fix rounds (tfix) or when the run repeats one before an earlier test-fix round
# (testsigseen() on HIDDENSIG, as testroute() blocks one, lib/mainred.sh), else one more fix round on the testFix
# seat, whose run's signature it keeps (testsigkeep()). That session's
# failure text is HIDDENFAIL alone, after the card prompt: no file name, no test name and no output, and none of
# <worktree>.test, which holds the card's own run. go: next (the fix round) or as block() leaves it.
hiddenfailed() {
  local says=$HIDDENFAIL t
  HIDDENFAIL=''
  record "$c" "$n" test fail "$(jq -cn --slurpfile x <(testrec "$wt" 1 "${sec:-0}") --argjson h "${HIDDENREC:-null}" '$x[0] + {reason: "a hidden test failed", hidden: $h}')"
  if [ "${tfix:-0}" -ge "$TESTFIXES" ]; then
    keepbody "$wt" "$issue"; block "$c" "$n" "$wt" "a hidden test still failed after the $tfix test-fix rounds; nothing landed."$'\n'"$says"; return
  fi
  if testsigseen "$wt" "${HIDDENSIG:-null}"; then
    keepbody "$wt" "$issue"; block "$c" "$n" "$wt" "a hidden test failed again $(testrepeatwhy); nothing landed."$'\n'"$says"; return
  fi
  tfix=$((${tfix:-0} + 1)); lintfixed=''; locked giveway "$c" "$wt" fixing; began "$c" "$n" fix; testsigkeep "$wt" "${HIDDENSIG:-null}" || :
  redbrief "$c" "$n" "$br"; t=$(session "$wt" "$sprompt"$'\n\n'"$says" fix testFix "$says" "$sprompt") || { block "$c" "$n" "$wt" "fix: $t"; return; }
  fixed=$((fixed + 1)); t=$(mutsession "$c" "$n" "$wt" "$sprompt"$'\n\n'"$says" fix testFix "$t") || { block "$c" "$n" "$wt" "fix: $t"; return; }
  checked "$c" "$n" "$wt" "$issue" "$sprompt" fix "$t" || return
  go=next
}
