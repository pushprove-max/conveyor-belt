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
HIDDENFILES=5     # the most files one issue's store holds
HIDDENSAYS=200    # the longest --says text, in characters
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
# lib/suiterecord.sh), each run's files (<worktree>.*) new. Sets hr_rc to its exit and hr_out to the lines between
# `== <path>` and its end line, excluding `TESTRUN sec\t` timing lines. These stay in the log for timed().
# When the run gave no result (voidrun(), lib/testrun.sh: no command ran, a signal, logs that name no test),
# sets hr_why to why and fails.
hiddenone() { # <worktree> <path>
  local o l=()
  hr_out=''; rm -rf "$1".*; printf 'fail\t%s\n' "$2" > "$1.rerun"
  TEST_RUN=''; tests "$1" test.fileCommand alone > /dev/null 2>&1; hr_rc=$?
  mapfile -t l < <(testlogs "$1")
  [ ${#l[@]} = 0 ] || hr_out=$(awk -v p="$2" '
    on && ($0 == "-- FAIL " p || $0 == "-- ok " p) { exit }
    on && index($0, "TESTRUN sec\t") != 1 { print }
    $0 == "== " p { on = 1 }
  ' "${l[@]}")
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
# Whether card <card> (of issue <part>, 0 for a card with no issue) is the last part of the split of #<parent>: it is a
# part (slicepart(), lib/paths.sh), and each other part has landed on main, is done on main or was shut, by the one rule
# that closes the parent (umbrellas(), lib/slices.sh), read with this card counted as landed. 0 when it is; 1 when it
# is not (another part is open, or landed off main); 2 when the records or main cannot be read.
hiddenlast() { # <parent> <card> <part>
  local o
  slicepart "$1" "$3" "$2" || return 1
  o=$(umbrellas "[{\"number\": $1}]" "$(jq -cn --arg c "$2" --argjson n "$3" '{step: "landed", card: $c, issue: $n}')" 2>/dev/null) || return 2
  grep -qxF $'split\t'"$1" <<<"$o"
}
# Whether <issue json> is a split part whose parent has hidden.json (hiddenbegin(), landone() in lib/claim.sh).
# Prints the parent issue number when it is; fails otherwise.
hiddenpart() { # <issue json>
  local sp
  sp=$(sliceparent "$1"); [ -n "$sp" ] && [ -e "$HIDDEN/$sp/hidden.json" ] && printf '%s\n' "$sp"
}
# The start of the Test step (cardtest(), lib/cardland.sh, at its began line): whether a split part is the last part
# then (hiddenlast()), kept in HIDDENAT for hiddentest(), so a part whose step started while another part was open runs
# no hidden file, even when that part lands during its tests. HIDDENAT is hiddenlast()'s exit, or '' for a card that is
# no part or whose parent has no hidden.json.
hiddenbegin() { # <card> <issue number> <issue json>
  local sp
  HIDDENAT=''
  sp=$(hiddenpart "$3") || return 0
  hiddenlast "$sp" "$1" "$2"; HIDDENAT=$?
}
# The Test step's run of the hidden test files of the card's issue (cardlanding(), lib/cardland.sh), once its own tests
# passed, by any way (its own run, the repair lane, redelse()). A split part (sliceparent(), lib/paths.sh) runs the
# files of its parent's store, and only as the last part when its step started (HIDDENAT, hiddenbegin()), on a commit
# that has main under it; a slice cut from it later is a part too, so it runs them again, on its own card's record and
# log. Nothing, exit 0, for issue 0 that is no part, an issue with no hidden.json or with no entry in it, a part that
# was not the last when its step started, and a last part whose HEAD is behind main. Else it makes the card's commit (its staged change on its HEAD, as
# checks() makes it, lib/donewhen.sh) and that change's `git patch-id --stable`, a worktree of that commit of its own
# ($CARDS/hiddenrun/<card>.<random>, with deps(), removed at the end), puts each stored file at its path there, and
# runs each through hiddenone() in a subshell, so the Test step's TEST_* values that the card's test line reads stay
# those of its own run. The full output of each run is added to $HIDDEN/<issue>/runs/<card>.log. Sets HIDDENREC to
# {commit, patchId, files: [{path, says, rc, seconds}], pass, seen} (says: the sentence the run gave the fixer, for the
# Board's Hidden tests pill; seen: hiddenseen() marked the card). Exit 1 when a file failed: HIDDENFAIL is then a line
# HIDDENFIXLINE<says> for each failed file, and HIDDENSIG the failures for testsig() (lib/attempts.sh): {files: [{file:
# <path>, fail: "exit <rc>", output: "<the stored file's sha256> <the sha256 of its output>"}]}, so a file that put
# replaced with different bytes is a new failure, whatever it prints (changing only --says keeps the same sha256). Exit 2 when the list is refused (hiddenentries()), the worktree could
# not be made, a path is through a link there, a run gave no result or its output could not be kept in the log:
# HIDDENWHY says why, with no path and no output.
hiddentest() { # <card> <issue number> <worktree> <issue json>
  local d=$HIDDEN/$2 j o i p r s ps=() base head pid hwt snap log why='' rec='[]' fail='' sig='[]' sp
  HIDDENREC='' HIDDENFAIL='' HIDDENWHY='' HIDDENSIG=''
  sp=$(sliceparent "$4")
  if [ -n "$sp" ]; then
    d=$HIDDEN/$sp; [ -e "$d/hidden.json" ] || return 0
    case ${HIDDENAT:-1} in 0) ;; 1) return 0 ;; *) HIDDENWHY="the records could not be read, so whether each other part of #$sp has ended is not known"; return 2 ;; esac
    # The last part runs them on a commit with main as it is now under it, so with each landed part. A HEAD behind main
    # runs none here: the fit after this (cardlanding()) brings it onto main, and the step starts again there.
    git -C "$3" merge-base --is-ancestor "refs/heads/$BRANCH" HEAD 2>/dev/null
    case $? in 0) ;; 1) return 0 ;; *) HIDDENWHY="main ($BRANCH) or the card's commit could not be read, so the hidden test files of #$sp did not run"; return 2 ;; esac
  else
    [[ $2 =~ ^[1-9][0-9]*$ ]] && [ -e "$d/hidden.json" ] || return 0
  fi
  hwt=$CARDS/hiddenrun/$1.$(od -An -N6 -tx1 /dev/urandom | tr -d ' \n') log=$d/runs/$1.log
  # put may change the store while the files run: the run reads one copy of it (snap, which hiddenone()'s <worktree>.*
  # does not match), so each file it runs is the one whose sha256 it checked and whose says it gives the fixer. The
  # copy is made under the store's lock, which put holds from its file's write to its hidden.json's, so no copy has
  # the one of a put and not the other. A store with no hidden.json under the lock was dropped (`hidden drop`) since the
  # look above: it has no file to run (exit 3 of the copy). Bug: the copy of the dropped file failed, and blocked the card.
  snap=$hwt-store
  mkdir -p "$snap" && ( flock 9 || exit 1; [ -e "$d/hidden.json" ] || exit 3
    cp -- "$d/hidden.json" "$snap/" && { [ ! -e "$d/files" ] || cp -R -- "$d/files" "$snap/"; } ) 2>/dev/null 9>>"$HIDDEN/.lock"
  case $? in
    0) ;;
    3) rm -rf "$snap"; return 0 ;;
    *) rm -rf "$snap"; HIDDENWHY="the issue's hidden test files could not be read"; return 2 ;;
  esac
  j=$(hiddenentries "$snap") || { rm -rf "$snap"; HIDDENWHY="the issue's list of hidden test files is refused: $j"; return 2; }
  mapfile -t ps < <(jq -r '.[].path' <<<"$j"); [ ${#ps[@]} != 0 ] || { rm -rf "$snap"; return 0; }
  base=$(git -C "$3" rev-parse -q --verify HEAD 2>&1) && head=$(cd "$3" && git commit-tree "$(git write-tree)" -p "$base" -m "conveyor hidden tests" 2>&1) \
    && pid=$(git -C "$3" diff "$base" "$head" | git -C "$3" patch-id --stable 2>&1) \
    || { rm -rf "$snap"; HIDDENWHY="the card's change could not be made a commit for its hidden tests: ${pid:-${head:-$base}}"; return 2; }
  pid=${pid%% *}
  mkdir -p "${d}/runs" && printf '=== %s: card %s, commit %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$1" "$head" >> "$log" \
    || { rm -rf "$snap"; HIDDENWHY="the log of the issue's hidden test runs could not be written"; return 2; }
  pushgatelive "$3" "running the issue's hidden test files"
  if ! o=$({ git -C "$MAIN" worktree add -q --detach "$hwt" "$head" && deps "$hwt"; } 2>&1 < /dev/null); then
    tadrop "$hwt"; rm -rf "$hwt".* "$snap"; rm -f "$3.live" "$3.live.tmp"; HIDDENWHY="the copy of the card's commit to run its hidden tests in could not be made: ${o:0:300}"; return 2
  fi
  for i in "${!ps[@]}"; do
    p=${ps[i]}
    if hiddenlinked "$hwt" "$p" > /dev/null; then why="entry $((i + 1)) is in a folder that is a link in the copy of the card's commit"; break; fi
    { mkdir -p "$(dirname "$hwt/$p")" && cp -- "$snap/files/$p" "$hwt/$p"; } 2> /dev/null || { why="entry $((i + 1)) could not be put in the copy of the card's commit"; break; }
    pushgatelive "$3" "running hidden test $((i + 1)) of ${#ps[@]}"
    s=$SECONDS
    # Each failed file's output, without the run's own worktree path, goes to <worktree>.hout as a digest for HIDDENSIG.
    o=$(if hiddenone "$hwt" "$p"; then echo "$hr_rc"; printf '%s' "${hr_out//"$hwt"/}" | p_sha256 > "$hwt.hout"; else echo "no result: $hr_why" > "$hwt.why"; fi)
    # A run whose output is not kept whole in the log has no result the step can stand on, a pass too.
    ( printf -- '--- %s\n' "$p" && for t in "$hwt.test" "$hwt.why"; do [ ! -e "$t" ] || cat -- "$t" || exit 1; done \
      && printf -- '--- %s: exit %s\n' "$p" "${o:-none}" ) 2>/dev/null >> "$log" \
      || { why="the output of entry $((i + 1)) could not be kept in the log of the issue's hidden test runs"; break; }
    [[ $o =~ ^[0-9]+$ ]] || { why="entry $((i + 1)) gave no result: its log is kept with the issue's hidden test files"; break; }
    rec=$(jq -c --arg p "$p" --argjson r "$o" --argjson s "$((SECONDS - s))" --argjson i "$i" --argjson e "$j" \
      '. + [{path: $p, says: $e[$i].says, rc: $r, seconds: $s}]' <<<"$rec")
    [ "$o" = 0 ] && continue
    fail+=$HIDDENFIXLINE$(jq -r --argjson i "$i" '.[$i].says' <<<"$j")$'\n'
    sig=$(jq -c --argjson i "$i" --arg p "$p" --arg r "$o" --arg h "$(cat "$hwt.hout" 2>/dev/null)" --argjson e "$j" \
      '. + [{file: $p, fail: "exit \($r)", output: "\($e[$i].sha256) \($h)"}]' <<<"$sig")
  done
  tadrop "$hwt"; rm -rf "$hwt".* "$snap"; rm -f "$3.live" "$3.live.tmp"
  [ -z "$why" ] || { HIDDENWHY="a hidden test file of the issue could not run: $why"; return 2; }
  r=true; [ -z "$fail" ] || r=false
  s=false; [ ! -e "$3.hiddenseen" ] || s=true # hiddenseen(): a build or fix session of the card named the store's folder
  HIDDENREC=$(jq -cn --arg c "$head" --arg p "$pid" --argjson f "$rec" --argjson ok "$r" --argjson s "$s" '{commit: $c, patchId: (if $p == "" then null else $p end), files: $f, pass: $ok, seen: $s}')
  [ -z "$fail" ] || { hiddenauthorcaught "${d##*/}" "$rec" "$j"; HIDDENFAIL=${fail%$'\n'} HIDDENSIG=$(jq -c '{files: .}' <<<"$sig"); return 1; }
}
# Updates pilot hidden-test author artifacts ($ST/kept/<card>/<card>.hiddenauthor.json, or under
# $ST/kept-dropped/<time>-<issue>/<card>/ after `retry --fresh`, lib/hiddenauthor.sh) for all author cards recorded
# on <issue> (active, retried or archived). Matches <entries json> ([{path, sha256}]) strictly against each artifact's
# acceptedSha256 so owner-supplied files are never counted. Mode `caught` updates caughtPaths and defectsCaught; mode
# `fp` updates falsePositivePaths and falsePositives. Warns when a recorded author card's artifact is missing from both
# locations (leaving rc 0 so `hidden drop` still completes). Caller holds $HIDDEN/.lock.
hiddenauthormark() { # <issue> <entries json> <caught | fp>
  local n=$1 entries=$2 mode=$3 cs ac af m hit tmp rc=0
  [[ $n =~ ^[1-9][0-9]*$ ]] || return 0
  cs=$(set -o pipefail; { stdb ask issue cards "$n" && stdb ask issue retried "$n" && endedrecs; } \
    | jq -rR --argjson n "$n" --arg repo "$REPO" \
        'fromjson? | objects | select(.step == "hiddenauthor" and .issue == $n and .repo == $repo) | .card | strings' | sort -u) \
    || { echo "conveyor: issue $n: could not read card records for hidden-test author yield" >&2; return 1; }
  [ -n "$cs" ] || return 0
  while IFS= read -r ac; do
    [ -n "$ac" ] || continue
    af=''
    for m in "$ST/kept/$ac/$ac.hiddenauthor.json" "$ST"/kept-dropped/*/"$ac/$ac.hiddenauthor.json"; do
      [ -e "$m" ] || [ -L "$m" ] || continue
      af=$m; break
    done
    [ -n "$af" ] || { echo "conveyor: card $ac: hidden-test author artifact $ac.hiddenauthor.json not found in $ST/kept or $ST/kept-dropped" >&2; continue; }
    [ -f "$af" ] && [ ! -L "$af" ] || { echo "conveyor: card $ac: hidden-test author artifact $af is not a regular file" >&2; rc=1; continue; }
    hit=$(jq -r --argjson e "$entries" '(.acceptedSha256 // {}) as $ah
      | [$e[] | select((.path | type) == "string" and (.sha256 | type) == "string" and $ah[.path] == .sha256) | .path] | length' "$af" 2>/dev/null) \
      || { echo "conveyor: card $ac: could not read hidden-test author artifact $af" >&2; rc=1; continue; }
    [ "${hit:-0}" -gt 0 ] || continue
    tmp=$(mktemp "${af%/*}/.hiddenauthor.XXXXXX" 2>/dev/null) || { echo "conveyor: card $ac: could not update hidden-test author yield in $af" >&2; rc=1; continue; }
    jq --argjson e "$entries" --arg m "$mode" '(.acceptedSha256 // {}) as $ah
      | ([$e[] | select((.path | type) == "string" and (.sha256 | type) == "string" and $ah[.path] == .sha256) | .path]) as $hit
      | if $m == "caught" then (((.caughtPaths // []) + $hit) | unique) as $all | .caughtPaths = $all | .defectsCaught = ($all | length)
        else (((.falsePositivePaths // []) + $hit) | unique) as $all | .falsePositivePaths = $all | .falsePositives = ($all | length) end' "$af" > "$tmp" 2>/dev/null \
      && mv -f "$tmp" "$af" 2>/dev/null \
      || { rm -f "$tmp"; echo "conveyor: card $ac: could not update hidden-test author yield in $af" >&2; rc=1; }
  done <<<"$cs"
  return "$rc"
}
# Records failed authored hidden tests after the builder's own tests passed without blocking the Test step.
hiddenauthorcaught() { # <issue> <rec json> <entries json>
  local n=$1 failed
  failed=$(jq -cn --argjson r "$2" --argjson e "$3" '([$e[] | {(.path): .sha256}] | add // {}) as $h
    | [$r[] | select(.rc != 0) | {path: .path, sha256: $h[.path]} | select(.sha256 != null)]') || return 0
  [ "$failed" != '[]' ] || return 0
  mkdir -p "$HIDDEN" || return 0
  ( flock 9 && hiddenauthormark "$n" "$failed" caught ) 9>>"$HIDDEN/.lock" \
    || echo "conveyor: issue $n: could not update hidden-test author yield" >&2
  return 0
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
    keepbody "$wt" "$issue"; block "$c" "$n" "$wt" "a hidden test failed again $(testrepeatwhy "${tfix:-}"); nothing landed."$'\n'"$says"; return
  fi
  tfix=$((${tfix:-0} + 1)); lintfixed=''; locked giveway "$c" "$wt" fixing; began "$c" "$n" fix; testsigkeep "$wt" "${HIDDENSIG:-null}" || :
  redbrief "$c" "$n" "$br"; t=$(session "$wt" "$sprompt"$'\n\n'"$says" fix testFix "$says" "$sprompt") || { block "$c" "$n" "$wt" "fix: $t"; return; }
  fixed=$((fixed + 1)); t=$(mutsession "$c" "$n" "$wt" "$sprompt"$'\n\n'"$says" fix testFix "$t") || { block "$c" "$n" "$wt" "fix: $t"; return; }
  checked "$c" "$n" "$wt" "$issue" "$sprompt" fix "$t" || return
  go=next
}
