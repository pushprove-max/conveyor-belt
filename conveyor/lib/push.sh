# SPDX-License-Identifier: Apache-2.0
declare -F gh_run >/dev/null 2>&1 || . "${BASH_SOURCE[0]%/*}/tracker.sh" || return 1 # gh_run()
. "${BASH_SOURCE[0]%/*}/repeats.sh" || return 1 # repeatfile(), which block() calls
. "${BASH_SOURCE[0]%/*}/claudelast.sh" || return 1 # claudepurge(), ocpurge(), agypurge() and cardacctdir(), which tidy() calls
. "${BASH_SOURCE[0]%/*}/dwopen.sh" || return 1 # dwopen(), which landone() calls (lib/claim.sh), and dwkept(), which pushone() calls
. "${BASH_SOURCE[0]%/*}/shotfind.sh" || return 1 # shotfind(), which keepshots(), beforeshots(), mockup.sh and review.sh call
. "${BASH_SOURCE[0]%/*}/ci.sh" || return 1 # cicheck(), cireleaseprep(), cireleasegate(), cidoctor()
# The main checkout's dependencies: a link for each path of the pack's linkFromMain that main has as a folder,
# its parent folders made first when the worktree has none.
# A link is not a folder, so an ignore rule with a trailing slash lets `git add -A` stage it: the exclude file (git
# keeps one for the repository, read by every worktree of it) names each path outright, from the worktree's top.
# Then the pack's worktree.setup, when it has one, runs once in the worktree (from its top, its output kept back):
# the install command of a project whose dependencies are not linked. When it fails, its last lines are the reason.
NODEPS="worktree: the engine could not link the dependencies of the main checkout" # how the blocked reason starts: block() reads it
deps() { # <worktree>; prints why when it fails
  local d p ps l s o
  local -A ex=()
  # The exclude file's lines are read once, not grepped for each path (#532); a line added here is added to them too.
  { packget linkFromMain ps worktree.setup s && d=$(git -C "$1" rev-parse --path-format=absolute --git-path info/exclude) && mkdir -p "${d%/*}" \
    && { [ ! -f "$d" ] || while IFS= read -r l || [ -n "$l" ]; do ex[x$l]=1; done < "$d"; } \
    && while IFS= read -r -d '' p; do
         { [ -n "${ex[x/$p]:-}" ] || { echo "/$p" >> "$d" && ex[x/$p]=1; }; } && { [ ! -d "$MAIN/$p" ] || { mkdir -p "$(dirname "$1/$p")" && ln -sfn "$MAIN/$p" "$1/$p"; }; } || return 1
       done < <(jq -j '.[] | "\(.)\u0000"' <<<"$ps"); } 2>&1 || return 1
  [ -z "$s" ] || o=$(cd "$1" && bash -c "$s" 2>&1 < /dev/null) || { echo "worktree.setup ($s) failed (exit $?): $(tail -n 20 <<<"$o")"; return 1; }
}
# The dependency folders of a checkout, one path a line from its top: each folder git ignores and does not track
# (none inside another ignored folder) whose name is one a package manager or build tool fills, at any depth, so the
# node_modules of each package of a workspace too. A link is no folder of the checkout: main's own links are left out.
DEPNAMES=' node_modules .venv venv vendor target .gradle Pods bower_components .bundle .dart_tool elm-stuff '
depdirs() { # <checkout>
  local p
  while IFS= read -r -d '' p; do
    p=${p%/}; [[ $DEPNAMES == *" ${p##*/} "* ]] && [ -d "$1/$p" ] && [ ! -L "$1/$p" ] && printf '%s\n' "$p"
  done < <(git -C "$1" ls-files -z --others --ignored --exclude-standard --directory 2>/dev/null)
  return 0
}
# The dependency folders of the main checkout that a worktree lacks, joined by ", ": each one whose parent folder the
# worktree has (a folder the worktree has no package for is not one its tests need). Empty: none missing.
depsmissing() { # <worktree>
  local p m=''
  while IFS= read -r p; do
    [ -n "$p" ] && [ ! -e "$1/$p" ] && { [[ $p != */* ]] || [ -d "$1/${p%/*}" ]; } && m+="${m:+, }$p"
  done < <(depdirs "$MAIN")
  [ -z "$m" ] || printf '%s\n' "$m"
}
# The missing dependency folders of <worktree> (depsmissing()) that <test output> points to, joined by ", ".
# Empty when <worktree> misses none, <test output> is missing or empty, or <test output> shows no missing-dependency
# evidence (an ordinary assertion failure in a repo with an unrelated ignored dependency folder is not a setup block).
# Explicit missing-path references take precedence; else generic loader, module, binary or ENOENT evidence blames the
# missing folders whose parent directory appears in <test output>, or all of depsmissing() when none does.
depsblame() { # <worktree> <test output>
  local m
  m=$(depsmissing "$1")
  [ -n "$m" ] && [ -n "${2:-}" ] && [ -s "$2" ] || return 0
  tr -d '\000\r' < "$2" 2>/dev/null | DEPS_MISSING=$m awk '
    function tok(s, needle, slash,   off, p, b, a) {
      off = 1
      while ((p = index(substr(s, off), needle)) > 0) {
        p = off + p - 1
        b = (p > 1 ? substr(s, p - 1, 1) : "")
        a = substr(s, p + length(needle), 1)
        if (b !~ /[A-Za-z0-9_.-]/ && a !~ /[A-Za-z0-9_.-]/ && (!slash || b == "/" || a == "/")) return 1
        off = p + 1
      }
      return 0
    }
    BEGIN {
      m = ENVIRON["DEPS_MISSING"]
      n = split(m, paths, ", ")
      for (i = 1; i <= n; i++) {
        pslash[i] = (index(paths[i], "/") == 0)
        if (!pslash[i]) {
          d = paths[i]; sub(/\/[^\/]+$/, "", d)
          par[i] = d
          dslash[i] = (index(d, "/") == 0)
        }
      }
      gen = 0
    }
    {
      gsub(/\033\[[0-9;]*m/, "")
      for (i = 1; i <= n; i++) {
        if (!hitp[i] && tok($0, paths[i], pslash[i])) hitp[i] = 1
        if (!hitd[i] && par[i] != "" && tok($0, par[i], dslash[i])) hitd[i] = 1
      }
      if (!gen && ($0 ~ /([Cc]annot find (module|package)|ERR_MODULE_NOT_FOUND|MODULE_NOT_FOUND|ModuleNotFoundError|No module named|ImportError|[Ff]ailed to resolve import|[Cc]annot resolve|[Cc]an'\''t resolve|command not found|(^|[[:space:]\/])sh: ([0-9]+: )?[^:]+: not found$|(^|[^A-Za-z0-9_])ENOENT([^A-Za-z0-9_]|$)|LoadError|cannot load such file|no required module provides package)/)) gen = 1
    }
    END {
      out = ""
      for (i = 1; i <= n; i++) if (hitp[i]) out = (out == "" ? paths[i] : out ", " paths[i])
      if (out != "") { print out; exit }
      if (!gen) exit
      for (i = 1; i <= n; i++) if (hitd[i]) out = (out == "" ? paths[i] : out ", " paths[i])
      print (out != "" ? out : m)
    }
  '
}
# The blocked reason of a card whose tests failed in a worktree that lacks some of main's dependency folders.
depsreason() { # <the folders, from depsmissing or depsblame>
  echo "tests: $1 $([[ $1 == *", "* ]] && echo are || echo is) missing in the card's worktree; add $([[ $1 == *", "* ]] && echo them || echo it) to linkFromMain or set worktree.setup"
}

# One push of main to origin, for the loop (the reasons are in README.md): the commit main is at, checked out
# alone in $CARDS/push, pushed from there by its name, so the hook judges exactly the bytes the push carries. The git
# push, and so the hook, holds a slot of the machine's test pool, taken ahead of every test worker that waits for one
# (slot_first), on the slot's core (slot_mine): a machine full of test runs gives the
# project's pre-push checks a test unit's share, not a sliver of what is left (the owner, 2026-11-15). A loop started
# on a slot it holds already (CONVEYOR_TEST_SLOT: a loop an engine case runs) pushes on that one, as its tests run.
# The push, so the pre-push hook's test run, gets the load factor (CONVEYOR_LOAD_FACTOR: loadfactor(), lib/loadfactor.sh). When
# it works the commit, the remote and the branch are written to $PUSHED; when it fails, a push line under the given card (the last one landed)
# holds the commit, the end of what git and the hook said, and why it failed (kind: check or transport, with timedOut
# when the hook ended at its own time budget: pushkind(), lib/pushrun.sh; a check failure names the check: the word
# after the last "FAILED" the hook printed, else the pre-push hook). A hook that
# failed naming test files has them run alone first (hookalone()): when each passes, the same commit is pushed again
# through the hook, once (never with --no-verify); when that push works, the files go on the flaky-test record with one issue, held when rules.flakyheld is on (flakypush(), lib/flaky.sh), and each pushed line
# names them (flaky: {files, issues}). The worktree goes either way; nothing but this
# function writes in it, so a stale one (a push killed half way) is cleared before the next.
# A push the remote refuses because its main holds a commit this one lacks (landed there by hand) is made again in the
# same turn, of main merged with the remote's (remerge()), after the run before the push passes on the merge too; when
# they do not merge, the push line says so.
# A push that worked leaves its marks: under each landed card whose commit it carried (the commits it took
# to origin, past the last push that worked: pushed(), else past what origin held before), a `pushed` line; then, for each of those that has an issue, an `issue`
# line: ok once GitHub shows the issue closed (the commit's "Closes #N" closes it when main reaches origin, a moment
# after the push), fail when it is still open CLOSE_WAIT seconds later. Both push paths comment on remaining
# Done-when items (dwkept()). The cards of one push are asked about in
# turn, round after round, under one CLOSE_WAIT counted from the push: asked one after the other, each with a wait of
# its own, the eighth card's answer came after the snapshot had stopped holding it on the belt (it holds a pushed
# card with no issue line for CLOSE_WAIT + 300 s). Every card is asked about at least once; a GitHub that answers
# nothing (each call is given 20 s) is not asked past CLOSE_WAIT + 200 s, so the last issue line of a push is
# written within CLOSE_WAIT + 220 s of its pushed lines, and a card never asked about says so in its reason.
# Given a commit (the Board's Push landed: the one its full test run tested, fulltest()), that commit is pushed, not
# main as it is then. One the remote refuses for a commit of its own is not merged and pushed again: the merge is a
# commit the run did not test, so the push fails, saying so, and main is left as it is. One push at a time, the loop's or the Board's: they share the push worktree, so each holds $PUSHED.lock throughout.
# While a release run is under way nothing is pushed (relhold(), below): the push fails with exit 3, saying so
# (RELNOPUSH), with no push line, and the loop tries it again later. A caller that said it pushes before this runs
# (pushnow(), lib/fulltest.sh; pushanyway(), lib/pushanyway.sh) took its share of the hold first (holdtake()) and names
# it in RELKEPT: the push keeps that one, so a release run that began meanwhile waits for it rather than refusing it.
RELNOPUSH="a release run is under way, so nothing is pushed until it ends"
RELKEPT=''
# Each push writes its output, as it comes, to a log of its own in $PUSHLOGS (plog; the newest PUSHLOG_KEEP are kept),
# which the push record ($PUSHING, pushing()) names from the push's start; push() says where it is. At its end the
# push record is cleared and the push's result written to $PUSHLAST (pushlast(); health reads both, lib/views.sh).
PUSHLOGS=${STATE%/*}/pushlogs
PUSHLOG_KEEP=20
PUSHLAST=${STATE%/*}/pushlast
# The result of the loop's own push job alone (by loop), written with $PUSHLAST, for pushended(): a Push now or a
# full test run's refusal writes $PUSHLAST, never this one. pushturn() removes it as the job starts.
PUSHLOOP=$PUSHLAST.loop
PUSHSTATE=$PUSHLAST.worker
# The result of a full test run's push alone (by full), written with $PUSHLAST, for fullpush() (lib/fulltest.sh): a
# Push now refused while that push ran writes $PUSHLAST, never this one. Bug: fullpush() read $PUSHLAST, and a Push now
# written between the push's end and that read hid the push's own why, so the card's old push failure was given.
PUSHFULL=$PUSHLAST.full
# The last push that push-stop ended (commands/push-stop.sh), {sha, time}, for pushturn() and the loop's push():
# pushstopped() reads it, and pushturn() removes it as it starts the loop's next push.
PUSHSTOP=$PUSHLAST.stopped
# There while the last push that ended is not known to have failed in Conveyor's own push tests, for anywaycause()
# (lib/pushanyway.sh). Each push writes it before it sends or tests anything, and only pushtests() removes it, once the
# push line that names the failed test files is written. So a push that ends with no line of its own, for any cause, is
# still seen as the last one. It holds the push's id (CONVEYOR_PUSH_JOB), or an empty line when the push before left one.
PUSHOPEN=$PUSHLAST.open
pushopen() {
  local job=$CONVEYOR_PUSH_JOB
  [ ! -e "$PUSHOPEN" ] || job=''
  printf '%s\n' "$job" > "$PUSHOPEN" || { pwhy="the start of this push could not be written to $PUSHOPEN"; echo "conveyor: $pwhy; nothing pushed" >&2; return 1; }
}
push() { # <card> <issue> [<commit>]
  local activepush=1
  local lk prlock='' rc hk=$RELKEPT plog logs pwhy='' pcheck='' pproc=$BASHPID pstart='' pushjob=''
  local requested=${EPOCHREALTIME/[.,]/}
  # Each program the push starts carries this mark, so push-stop finds one whose parent has ended.
  local -x CONVEYOR_PUSH_JOB=$pproc.$requested
  plog=$PUSHLOGS/$(date -u +%Y%m%dT%H%M%SZ)-$BASHPID.log
  mkdir -p "$PUSHLOGS" 2>/dev/null && : > "$plog" 2>/dev/null || plog=''
  logs=("$PUSHLOGS"/*.log); [ "${#logs[@]}" -le "$PUSHLOG_KEEP" ] || rm -f "${logs[@]:0:${#logs[@]}-PUSHLOG_KEEP}"
  echo "conveyor: the push's output is in ${plog:-no log: $PUSHLOGS could not be written}"
  # A push-stop that has just ended the push before this one may still clear its worktrees (pushshut()).
  if { exec {lk}>>"$PUSHED.lock"; } 2>/dev/null && flock "$lk" && pushshut :; then
    rc=0
    # The loop's push may have waited here while push-stop ended another one: it waits for PUSH_RETRY too (pushturn()).
    if [ -z "${PUSHBY:-}" ]; then
      local deadline='' stopmoved=''
      pushstopped; case $? in
        0) pwhy='push-stop ended the push before it, and main has not moved since'; rc=1 ;;
        2) pwhy="the last stop of a push ($PUSHSTOP) or main could not be read"; rc=1 ;;
      esac
      [ $rc = 0 ] || echo "conveyor: $pwhy; nothing pushed" >&2
    fi
    if [ $rc = 0 ] && [ -z "$hk" ]; then
      holdtake; rc=$?
      if [ $rc = 0 ]; then hk=$RELHOLDFD
      elif [ $rc = 1 ]; then pwhy=$RELNOPUSH; echo "conveyor: $pwhy" >&2; rc=3
      else pwhy='the release hold could not be made'; echo "conveyor: $pwhy; nothing pushed" >&2; rc=1; fi
    fi
    # The push begins once it holds the lock (pstart, the push record's started): a push waited for is not its time.
    if [ $rc = 0 ]; then
      pstart=$(date -u +%FT%TZ)
      pushjob=$(jq -cn --arg c "$1" --argjson i "${2:-0}" --arg by "${PUSHBY:-loop}" --arg s "$(p_started "$pproc")" --arg j "$CONVEYOR_PUSH_JOB" \
        '{card: $c, issue: $i, by: $by, procStarted: $s, job: $j}')
      if [ -n "${push_choice:-}" ]; then
        dispatchlog push "$1" landed "$push_event" "$push_choice"
      else
        dispatchlog push "$1" "${PUSHBY:-request}" "$requested" "${EPOCHREALTIME/[.,]/}"
      fi
      # Touch only the existing record. A heartbeat must never replace a progress write.
      local beat
      ( closefds
        timer=''
        trap '[ -z "$timer" ] || kill "$timer" 2>/dev/null; exit' TERM
        while :; do
          sleep 10 & timer=$!
          wait "$timer" || break
          timer=''
          kill -0 "$pproc" 2>/dev/null || break
          touch -c "$PUSHING"
        done
      ) & beat=$!
      # The PR lock can reuse either descriptor. Close it before Bash restores the push and release locks.
      {
        pushone "$@"; rc=$?
        [ -z "$prlock" ] || exec {prlock}>&-
      } {lk}>&- {hk}>&-
      kill "$beat" 2>/dev/null
      wait "$beat" 2>/dev/null || :
    fi
  else
    pwhy='the push lock could not be taken'; echo "conveyor: $pwhy; nothing pushed" >&2; rc=1
  fi
  # A push whose result is not written is no success, also when the remote took the commit.
  pushlast "$1" "$2" || [ $rc != 0 ] || rc=1
  [ -z "$lk" ] || exec {lk}>&-; [ -n "$RELKEPT" ] || [ -z "$hk" ] || exec {hk}>&-; return $rc
}
# The record of the push that ended ($PUSHLAST), written by push() at its end, with the push record of this shell's
# push cleared: {time, by (PUSHBY: loop; now for Push now; full for Push landed; anyway for Push anyway), card, issue, started (a push record of this push was
# written: false when it never got as far as main's commit; why then says why, else null), sha, ok (the remote holds
# that commit), main (main's commit then, else null), ahead (the commits of main the remote lacks then; health counts
# them again from main, as a push by hand moves the remote: lib/views.sh), check (the failed check of a pre-push hook
# that failed, else null), log}, and stopped, {by, why}, when push-stop ended it (pstopped, commands/push-stop.sh, which
# writes the result of the push that pproc names). An empty file: the last result could not be written.
pushlast() { # <card> <issue>
  # The record is written first to a file of this process alone: a Push now refused while a full test run's push
  # ends writes its own, so it cannot move this one away before it is copied to $PUSHFULL or $PUSHLOOP.
  local st=false s='' ok=false a n=() ahead m nw=$PUSHLAST.new.$BASHPID
  [ "$(jq -r '.pid' "$PUSHING" 2>/dev/null)" != "${pproc:-$BASHPID}" ] || { st=true; s=$(jq -r '.sha // ""' "$PUSHING"); }
  [ -z "$s" ] || ! atorigin "$s" || ok=true
  for a in "$(pushed)" "refs/remotes/$REMOTE/$BRANCH"; do
    [ -z "$a" ] || ! git rev-parse -q --verify "$a^{commit}" >/dev/null 2>&1 || n+=("$a")
  done
  m=$(git rev-parse -q --verify "refs/heads/$BRANCH^{commit}" 2>/dev/null) || m=''
  ahead=$(git rev-list --count "refs/heads/$BRANCH" --not "${n[@]}" 2>/dev/null) || ahead=null
  jq -cn --arg by "${PUSHBY:-loop}" --arg c "$1" --argjson i "${2:-0}" --argjson st "$st" --arg s "$s" --argjson ok "$ok" --argjson n "$ahead" \
    --arg k "$pcheck" --arg l "$plog" --arg w "$pwhy" --arg m "$m" --argjson stop "${pstopped:-null}" \
    '{time: (now | todate), by: $by, card: $c, issue: $i, started: $st, why: (if $st or $w == "" then null else $w end), sha: (if $s == "" then null else $s end),
      ok: $ok, main: (if $m == "" then null else $m end), ahead: $n, check: (if $k == "" then null else $k[0:100] end), log: (if $l == "" then null else $l end)}
      + (if $stop == null then {} else {stopped: $stop} end)' > "$nw" 2>/dev/null \
    && { [ -n "${PUSHBY:-}" ] || cp -f "$nw" "$PUSHLOOP" 2>/dev/null || :; } \
    && { [ "${PUSHBY:-}" != full ] || cp -f "$nw" "$PUSHFULL" 2>/dev/null || :; } && mv -f "$nw" "$PUSHLAST" \
    || { echo "conveyor: the push's result could not be written to $PUSHLAST" >&2; rm -f "$nw"
      # Emptied, which a full disk allows: health reads an empty file as a lost result, not an older push's as this one's.
      { : > "$PUSHLAST"; } 2>/dev/null || { echo "conveyor: $PUSHLAST could not be emptied, so it does not show that a result is lost" >&2; return 1; }
      # The push has ended all the same, so its record goes; push-stop keeps the one of a stop it could not record.
      [ "$st" = false ] || [ -n "${pstopped:-}" ] || rm -f "$PUSHING"
      return 1; }
  # The push record goes once the result is written, so a reader never finds neither.
  [ "$st" = false ] || rm -f "$PUSHING"
}
# Main's commit, read under the card records' lock (locked(), lib/records.sh). land() (lib/claim.sh), always run under
# that lock, moves main before it writes each landed line: read outside it, main can be a landing that has no landed
# line yet, so pushtests() runs none of the test files that landing changed and pushone() pushes it.
mainsha() { locked git rev-parse -q --verify "refs/heads/$BRANCH^{commit}" 2>/dev/null; }
# pushone()'s rules, set in its la (Land as), or its pwhy and it fails: the loop's push reads them again, Push when a card
# lands with Land as, from one read of the control record. pushturn() read the push rule in owed() before it read
# pushbatch(), so a push check that spanned the Board's saves (push off first, then Land as main and Push after a combined test
# run off) started a push the rule no longer allowed, to the new Land as. Push now and Push landed (PUSHBY) push whether
# the rule is on or off.
# PUSHRULEOFF: why a push of the loop did not start when the rule was turned off after the loop read it; the loop's next
# try of that landing does not wait for the pack's pushRetry time (pushended()).
PUSHRULEOFF='the rule Push when a card lands was turned off after the loop read it'
pushrules() {
  local cr
  { cr=$(ctl 2>/dev/null) && la=$(landas "$cr"); } || { pwhy="the rule Land as could not be read (the pack's push.landAs or the control record)"; echo "conveyor: $pwhy; nothing pushed" >&2; return 1; }
  [ -n "${PUSHBY:-}" ] || [ "$(jq -r '.rules.push' <<<"$cr")" != false ] \
    || { pwhy=$PUSHRULEOFF; echo "conveyor: $pwhy; nothing pushed" >&2; return 1; }
}
# pushone()'s run before the push on <commit>, which is the one pushed then (at). When main dealt with a failed file while
# the run looked for the landing that broke it (pushtests() exit 3), it runs again at once on that main. The files that
# passed alone on the first commit stay with the push (beforemerge). A full test run's push (PUSHBY full) runs no test
# file here, so it searches nothing and stays on the commit that run had. Push anyway runs no test file either, but its
# two quick checks (pushquick(), lib/pushanyway.sh), and any other push gives way to it, after its record is written. A
# push that runs no pre-push hook for the files Push anyway skipped (pushhookheld()) needs these two checks as well.
pushtested() { # <card> <issue> <commit>
  local m=$3 r quickwhy=''
  while :; do
    r=0
    pushing "$m" worktree
    if [ "${PUSHBY:-}" = anyway ]; then
      anywayconfirmed "$m" && pushquick "$m" && { pushskipfailed "$m" || { quickwhy='the failed test files of the last push could not be read'; false; }; } || r=1
    elif pushanywayruns; then
      rm -f "$PUSHING"; pwhy='Push anyway pushes what landed, so this push does not start'; echo "conveyor: $pwhy" >&2
      return 1
    else pushhookheld "$m"; [ -z "$nohook" ] || pushnohook "$m" || r=1; fi
    [ $r = 0 ] || { echo "conveyor: $quickwhy; nothing pushed" >&2
      record "$1" "$2" push fail "$(jq -cn --arg s "$m" --arg r "$quickwhy" --argjson g "$mark" '{sha: $s, reason: $r, sec: 0, kind: "transport"} + $g')"; return 1; }
    pushtests "$1" "$2" "$m" "${before[@]}" || r=$?
    [ $r != 0 ] || { at=$m; return 0; }
    [ $r = 3 ] || return 1
    beforemerge+=$PUSHFLAKY m=$PUSHMOVED
    echo "conveyor: the push starts again on main at ${m:0:12}" >&2
  done
}
# pushone()'s end when mainsha() gave no commit. Its push line is written in a subshell, as record() exits when it cannot
# write, which the same cause can bring: push() must still write the last push's result (pushlast()).
pushunread() { # <card> <issue>
  pwhy="main could not be read under the card records' lock"
  echo "conveyor: $pwhy; nothing pushed" >&2
  ( record "$1" "$2" push fail "$(jq -cn --arg r "$pwhy" --argjson g "$mark" '{sha: "", reason: $r, sec: 0, kind: "transport"} + $g')" ) \
    || echo "conveyor: this failed push has no line in the card records" >&2
}
# The worktree git push runs in, made anew. Run it, and the worktree's removal, under pushshut(): quickaddr()
# (lib/pushanyway.sh) reads the push address there while another push can run.
pushwtnew() { # <worktree> <commit>
  git worktree remove --force "$1" 2>/dev/null; rm -rf "$1"; git worktree prune
  git worktree add -q --detach "$1" "$2"
}
pushone() { # <card> <issue> [<commit>]
  local PUSHFLAKY='' beforemerge='' PUSHPASS='[]' PUSHSKIP='{"failed":[],"notRun":[]}' skipheld='' nohook='' hookheld=''
  local mark='{}' wt=$CARDS/push sha out rc=0 a c n s before=() nb=() got=() took=$SECONDS try m want=${3:-} at la to rh='' ff=() fl='' ho='' pf plim='' tmo stage=hook opts=()
  # Push anyway starts no hook, which can run the tests, so it waits for no test slot either.
  # mark: what each of its failed push lines adds (schema.py, stage).
  [ "${PUSHBY:-}" != anyway ] || { stage=push; opts=(--no-verify); mark='{"stage":"anyway"}'; }
  pushrules && pushopen || return 1
  to=$BRANCH; [ "$la" != pr ] || to=$LANDING
  pushfirst "$la" "$want"; case $? in 0) return 0 ;; 2) return 1 ;; esac
  # nb: what the pushed lines leave out: pushed() alone when it names a commit, else before (issue 3153).
  a=$(pushed) && a=$(git rev-parse -q --verify "$a^{commit}" 2>/dev/null) && before=("$a") && nb=("$a")
  a=$(git rev-parse -q --verify "refs/remotes/$REMOTE/$BRANCH^{commit}" 2>/dev/null) && before+=("$a") && [ ${#nb[@]} != 0 ] || nb=("${before[@]}")
  # Main as it is now, with its landed lines (mainsha()), runs the test files changed by its landings or failed in the last push first (pushtests()),
  # and that commit is pushed: one that lands meanwhile waits for the next push. A full run still owes batch checks.
  # at, the commit pushed, comes from pushtested() alone: with main unread there is none, so nothing is pushed.
  sha=$want
  [ -n "$want" ] || sha=$(mainsha) || { pushunread "$1" "$2"; return 1; }
  pushtested "$1" "$2" "$sha" || return 1
  # A pre-push hook that failed naming test files that each pass alone (hookalone()) failed under load, not in the
  # code: the same commit is pushed again through the hook, once (rh), never with --no-verify, as a hook that exited at
  # its first failed test never ran its later checks. When it passes, the files go on the flaky-test record (ff, fl:
  # flakypush(), given the first hook's output, ho). A file that fails alone too, or a hook that names none or fails
  # again, holds the push. The push record's stage (pushing()) is ready while the push worktree, its dependencies and a
  # test slot are got, then hook for as long as git push runs, then pushed or ended as git push exits.
  # git push and its hook run under pushTimeout times the hook's load factor (pf, plim: LOADSCALE, lib/testrun.sh), read
  # once the test slot is held, not before a wait for it; plim comes back from the subshell in $wt.limit.
  # skipheld: the test files that Push anyway skipped, which the hook is told to leave out (pushhookheld(), lib/pushanyway.sh).
  # A hook that fails in no other file is not run again: the same commit is pushed without it.
  while :; do
  for try in 1 2; do
    rm -f "$wt.trace" "$wt.limit"
    # The push's output goes to its log (plog) as it comes, and is kept in out for its push line.
    rc=0; sha=$(git rev-parse "$at" 2>&1) && pushing "$sha" ready && out=$(exec 8>&-; {
      pushenv e && { [ -z "$skipheld" ] || { printf '%s\n' "$skipheld" > "$wt.held" && e+=("CONVEYOR_SUITE_CACHED=$wt.held"); }; } \
        && pushshut pushwtnew "$wt" "$sha" && deps "$wt" && cd "$wt" \
        && { [ "$stage" = push ] || { slot_pool && { [ -n "$SLOT_HOME" ] || { slot_first && slot_mine; }; }; }; } && { pf=$(loadfactor); plim=$(awk -v n="$PUSH_TIMEOUT" -v f="$pf" "$LOADSCALE") || plim=$PUSH_TIMEOUT; echo "$plim" > "$wt.limit"; } \
        && pushshut pushing "$sha" "$stage" && {
          # Stage push runs no hook: the privacy scan stands in for it, and holds for one address (addrsame(), lib/pushanyway.sh).
          { [ "$stage" != push ] || addrsame "$wt"; } \
            && env "${e[@]}" CONVEYOR_LOAD_FACTOR="$pf" GIT_TRACE2_EVENT="$wt.trace" timeout --kill-after=30 "$plim" git push "${opts[@]}" "$REMOTE" "$sha:refs/heads/$to"
          a=$?; pushing "$sha" "$([ $a = 0 ] && echo pushed || echo ended)"; exit $a; }
    } 2>&1 < /dev/null | tee -a "${plog:-/dev/null}"; exit "${PIPESTATUS[0]}") && { [ "$la" = pr ] || echo "$sha $REMOTE $BRANCH" > "$PUSHED"; } || rc=$?
    # The remote refused the push (git's "[rejected]": its main holds a commit this one lacks): main takes the
    # remote's commits in a merge commit and, once the run before the push passes on it, is pushed again, once, in this
    # same turn. The worktree stays until they are fetched: the fetch is made from it, as the push was.
    # With Land as pr, origin's default branch is not pushed to, so there is nothing of it to merge. The hook's run
    # again (rh) merges nothing either: its files ran alone on this commit, not on the merge, so the next push makes it.
    [ $rc != 0 ] && [ $try = 1 ] && [ "$la" != pr ] && [ -z "$rh" ] && grep -qF '[rejected]' <<<"$out"; a=$?
    # Push anyway runs no test, so it may push that merge: pushtested() looks at it as at any commit it pushes.
    [ $a != 0 ] || [ -z "$want" ] || [ "${PUSHBY:-}" = anyway ] || { out+=$'\n'"$REMOTE/$BRANCH holds a commit ${sha:0:12} lacks: a merge with it is a commit the full test run did not test, so nothing is pushed"; a=1; }
    [ $a != 0 ] || m=$(theirs "$sha" "$wt") || { out+=$'\n'"the remote's commits were not merged into main: ${m:0:600}"; a=1; }
    pushshut git worktree remove --force "$wt" 2>/dev/null; plim=$(cat "$wt.limit" 2>/dev/null) || plim=''; rm -f "$wt.limit" "$wt.held"
    [ $a = 0 ] || break
    # Main is the merge with the remote's commits now (remerge()): a tree the run before the push has not run on, so it
    # runs there (pushtests()) before the merge is pushed, and a file that fails on it holds the push as on main's commit.
    beforemerge+=$PUSHFLAKY
    m=$(mainsha) || { pushunread "$1" "$2"; return 1; }
    pushtested "$1" "$2" "$m" || return 1
  done
  [ $rc != 0 ] && [ $rc != 124 ] && [ $rc != 137 ] && hookfailed "$wt.trace" || break
  if pushheldonly "$sha" "$out"; then hookheld=1; pushtested "$1" "$2" "$sha" || return 1; continue; fi
  [ -z "$rh" ] || break
  pushing "$sha" tests; m=$(hookalone "$sha" "$out") || { [ -z "$m" ] || out+=$'\n'"conveyor: $m"; break; }
  mapfile -t ff <<<"$m"; ho=$out; rh=1; at=$sha; echo "conveyor: the files the pre-push hook named passed alone; the hook runs again, once" >&2
  done
  took=$((SECONDS - took))
  # Why it failed (docs/cards.md, Push): check, the pre-push hook exited non-zero (it fails the same way on the same
  # commit, so the loop does not push again until main moves: checkheld()), or transport, anything else (git, the
  # network, the remote, the timeout), which a later try may get past. A failed check gets its fix card (pushred(), lib/mainred.sh).
  # A failed check names the test the output names failed (hookcheck(), lib/pushrun.sh), else the pre-push hook (pcheck,
  # for pushlast()); the push line names the push's log too. A check failure's reason ends with where the hook's tests failed (failat(), lib/failat.sh: the
  # push worktree's files, read from the commit), one line each; its excerpt is the failed test files' part of the hook's output (hookexcerpt(), lib/pushrun.sh), which health's pushError and the Foreman's push blocked wake and status show.
  [ $rc = 0 ] || { pushshut pushclosing true; pushkind $rc "$wt.trace" "$out"
    [ $a != check ] || pcheck=$(hookcheck "$wt.trace" "$out"); rm -f "$wt.trace"
    m=''; [ "$a" != check ] || m=$(failat "$wt" "$sha" <<<"$out" | sed 's/^/conveyor: a test of the hook failed at /')
    record "$1" "$2" push fail "$(jq -cn --arg s "$([[ $sha =~ ^[0-9a-f]{40,64}$ ]] && echo "$sha")" --argjson t "$took" --arg k "$a" --arg c "$pcheck" --arg l "${plog:-}" --argjson tmo "$tmo" --argjson g "$mark" \
    --arg x "$([ $a != check ] || hookexcerpt "$out")" --arg r "exit $rc (124 is the ${plim:-$PUSH_TIMEOUT}s timeout): $(tail -c 1200 <<<"${out:-$sha}" | tr -d '\000')${m:+$'\n'$m}" '{sha:$s,reason:$r,sec:$t,kind:$k}
      + $g + (if $tmo then {timedOut: true} else {} end) + (if $k == "check" then {check: $c[0:100]} else {} end) + (if $l == "" then {} else {log: $l} end) + (if $k == "check" and $x != "" then {excerpt: $x} else {} end)')"; [ $a != check ] || ! [[ $sha =~ ^[0-9a-f]{40,64}$ ]] || pushred "$sha" "$pcheck" "$1" "$2" "${plog:-}" "$(tail -c 1500 <<<"$out" | tr -d '\000')${m:+$'\n'$m}" || :; return; }
  rm -f "$wt.trace"
  rm -f "$PUSHED.tested.failed" || echo "conveyor: cannot clear failed push results after pushing $sha" >&2
  # The run before the push and the hook can both find flaky files.
  if [ ${#ff[@]} != 0 ]; then
    fl=$(flakypush "$sha" "$ho" 'pre-push hook' "${ff[@]}") || echo "conveyor: could not finish recording flaky hook files for $sha" >&2
    fl=${fl:-$(jq -cn '{files: $ARGS.positional, issues: []}' --args "${ff[@]}")}
  fi
  if [ -n "$beforemerge$PUSHFLAKY$fl" ]; then
    fl=$(jq -cs '{files: (map(.files[]) | unique), issues: (map(.issues[]) | unique)}' <<< "$beforemerge$PUSHFLAKY$fl")
    fl=",\"flaky\":$fl"
  fi
  if [ "${PUSHBY:-}" = anyway ]; then
    pushskipsave "$sha" || echo "conveyor: $sha is pushed, but the test files it skipped could not be written to $PUSHED.skipped: $PUSHSKIP" >&2
    fl+=",\"testsSkipped\":\"$ANYWAYWHO\""
  else
    # A file that Push anyway skipped and a landing changed has passed now, so no later push owes it a run.
    pushskippass "$sha" "$(jq -c 'map({(.): "ok"}) | add // {}' <<<"$PUSHPASS")" push || echo "conveyor: the passes of ${sha:0:12} could not be written to $PUSHED.skipped" >&2
  fi
  mapfile -t got < <(pushcards "$sha" "${nb[@]}")
  # With Land as pr: LANDING is read where the pull request is opened from (landingat(): git push can exit 0 and leave it
  # elsewhere), then the pull request is opened or updated. When either fails, the push line says why, and the push is owed
  # still (no pushed line). Each card's pushed line names the pull request (pr); no issue is waited on: they close at its merge.
  if [ "$la" = pr ]; then
    # Git runs the project's tests inside push. Serialize only the PR and card writes
    # with mergeone(), which asks the forge to merge exactly the head it read.
    exec {prlock}>>"$LANDPR.lock" && flock "$prlock" || { echo "conveyor: cannot lock the landing pull request after pushing $sha" >&2; return 1; }
    { m=$(landingat "$sha") && { m=$(landpr "${got[@]}") || { m="the commit is on $REMOTE/$LANDING, but $m"; false; }; }; } || { record "$1" "$2" push fail "$(jq -cn --arg s "$sha" --argjson t "$took" --arg r "$m" --arg l "${plog:-}" --argjson g "$mark" '{sha:$s,reason:$r,sec:$t,kind:"transport"} + $g + (if $l == "" then {} else {log: $l} end)')"; return 1; }
    echo "$sha $REMOTE $LANDING" > "$PUSHED"
    for a in "${got[@]}"; do read -r c n s <<<"$a"; record "$c" "$n" pushed ok "{\"sha\":\"$s\",\"sec\":$took,\"head\":\"$sha\",\"pr\":$m$fl}"; [ "$n" = 0 ] || dwkept "$c" "$n" "$s"; done
  else
    for a in "${got[@]}"; do read -r c n s <<<"$a"; record "$c" "$n" pushed ok "{\"sha\":\"$s\",\"sec\":$took,\"head\":\"$sha\"$fl}"; done
  fi
  if [ -s "$MAINRED" ]; then
    pushfixes "$sha" >&2 || echo "conveyor: pushed $sha but could not check all blocked fix cards" >&2
  fi
  [ "$la" != pr ] || return 0
  pushclosed "${got[@]}"
}

# A direct push checks every issue, even if posting its reminder failed.
# Only the issue repository itself can close issues on push.
pushclosed() { # <card issue sha>...
  local a c n s t state round=0 pend=() rest=() auto_close=true payload err=''
  local -A said=()
  for a in "$@"; do
    read -r c n s <<<"$a"
    [ "$n" != 0 ] || continue
    pend+=("$a")
  done
  [ ${#pend[@]} != 0 ] || return 0
  if declare -F _tracker_cap >/dev/null 2>&1; then auto_close=$(_tracker_cap close_on_push); fi
  if [ "$auto_close" = true ] && _push_use_forge; then
    auto_close=$(tracker_call shares_issue_repo) || return 1
  fi
  for a in "${pend[@]}"; do
    read -r c n s <<<"$a"
    dwkept "$c" "$n" "$s" main "$auto_close"
  done
  if [ "$auto_close" = false ]; then
    for a in "${pend[@]}"; do
      read -r c n s <<<"$a"
      payload=$(jq -cn --argjson n "$n" --arg c "Landed on $BRANCH in $s." '{number: $n, reason: "completed", comment: $c}') || payload=''
      if [ -n "$payload" ] && err=$(tracker_write close_issue "$payload" 2>&1 >/dev/null); then
        record "$c" "$n" issue ok
      else
        record "$c" "$n" issue fail "$(jq -cn --arg r "tracker could not close issue #$n after the push of $s: ${err:0:400}" '{reason:$r}')"
      fi
    done
    return 0
  fi
  t=$SECONDS
  while [ ${#pend[@]} != 0 ]; do
    round=$((round + 1)); rest=()
    for a in "${pend[@]}"; do
      read -r c n s <<<"$a"
      if [ $((SECONDS - t)) -ge "$CLOSE_WAIT" ] && { [ -n "${said[$c]:-}" ] || [ "$round" -gt 1 ] || [ $((SECONDS - t)) -ge $((CLOSE_WAIT + 200)) ]; }; then rest+=("$a"); continue; fi
      state=$(gh_run --timeout 20 issue view "$n" --json state 2>/dev/null | jq -r '.state // ""' 2>/dev/null) || state=''
      [ -z "$state" ] || said[$c]=1
      if [ "$state" = CLOSED ]; then record "$c" "$n" issue ok; else rest+=("$a"); fi
    done
    pend=("${rest[@]}"); [ $((SECONDS - t)) -lt "$CLOSE_WAIT" ] || break
    [ ${#pend[@]} = 0 ] || sleep 5 8>&-
  done
  for a in "${pend[@]}"; do
    read -r c n s <<<"$a"
    record "$c" "$n" issue fail "$(jq -cn --arg r "$([ -n "${said[$c]:-}" ] && echo "GitHub still shows the issue open" || echo "GitHub gave no answer about the issue in the") $((SECONDS - t)) s after the push of $s" '{reason:$r}')"
  done
}
. "$HERE/lib/pushrun.sh" || exit 1 # the run before a push (pushtests()) and a failed hook's files run alone (hookalone())
. "$HERE/lib/pushanyway.sh" || exit 1 # Push anyway (pushanyway()) and the test files it skipped (pushskips())
# pushenv <array name>: the pack's push.env as NAME=value items for `env "${<array>[@]}"`, which the push, its hook
# and each fetch and push check made as the push is made run under (pushone(), theirs(), prfetch(), landingat(),
# pushgaterun() in lib/contract.sh), with core.fsmonitor=false after its own pairs (nofsmonitor(),
# lib/nofsmonitor.sh). Fails (1) when push.env cannot be read or its GIT_CONFIG_COUNT is not a count.
# shellcheck disable=SC2034 # pa: a name for the caller's array, which it fills
pushenv() {
  local pv
  packget push.env pv || return 1
  local -n pa=$1
  pa=(); [ -z "$pv" ] || mapfile -d '' -t pa < <(jq -j 'to_entries[] | "\(.key)=\(.value)\u0000"' <<<"$pv")
  nofsmonitor "$1"
}
# The remote's commits a refused push lacks, merged into main (remerge()). They are fetched as the push was made:
# with the pack's push.env (what lets the push reach the remote lets the fetch too), from the push worktree (a
# relative URL names the same repository from there only), and from where the push went: every URL the remote pushes
# to, as git resolves them under push.env (a pushurl may be set there), each fetched and merged in turn, for the
# commit that refused the push is at any of them, not only the first, and may be at none the remote fetches from.
# Each is fetched as a remote of its own that has that one URL and every other setting of the remote (its
# uploadpack, its proxy: a URL fetched bare would lose them, and git fetches a named remote from its first URL only).
# Prints why when a fetch or a merge fails, or no URL holds a commit main lacks.
# Read remote.$REMOTE.* settings (excluding url and pushurl) from <worktree> under <env array name> into
# <out array name> as "key\nvalue" (or "key" when valueless), and advance <name var> until no config key uses it.
remotecfg() { # <worktree> <env array name> <name var> <out array name>
  local -n _rc_e=$2 _rc_n=$3 _rc_out=$4
  local _rc_cfg=() _rc_kv _rc_k
  # git config -z: a key, a newline and its value; a key alone is a setting with no value (true).
  mapfile -d '' -t _rc_cfg < <(cd "$1" && { [ "${#_rc_e[@]}" = 0 ] || export "${_rc_e[@]}"; } && git config -z --get-regexp '^remote\.' 2>/dev/null)
  # A name no remote has: one that is set already would keep its own URLs, first, and its other settings.
  while [[ $'\n'$(printf '%s\n' "${_rc_cfg[@]%%$'\n'*}") == *$'\n'"remote.${_rc_n}."* ]]; do _rc_n+=-1; done
  _rc_out=()
  for _rc_kv in "${_rc_cfg[@]}"; do
    _rc_k=${_rc_kv%%$'\n'*}; _rc_k=${_rc_k#"remote.$REMOTE."}
    [[ $_rc_k != *.* && $_rc_k != url && $_rc_k != pushurl ]] || continue
    [[ $_rc_kv == *$'\n'* ]] && _rc_out+=("${_rc_k}"$'\n'"${_rc_kv#*$'\n'}") || _rc_out+=("$_rc_k")
  done
}
theirs() { # <the commit that was pushed> <the push worktree>
  local e u us m x kv k n=conveyor-pushed rcfg=() c=() at=$1
  pushenv e || return 1
  us=$(cd "$2" && env "${e[@]}" git remote get-url --push --all "$REMOTE" 2>&1) || { echo "$us"; return 1; }
  remotecfg "$2" e n rcfg
  for kv in "${rcfg[@]}"; do
    k=${kv%%$'\n'*}
    [[ $kv == *$'\n'* ]] && c+=(-c "remote.$n.$k=${kv#*$'\n'}") || c+=(-c "remote.$n.$k")
  done
  while IFS= read -r u; do
    m=$(cd "$2" && GIT_TERMINAL_PROMPT=0 env "${e[@]}" timeout --kill-after=30 "$PUSH_TIMEOUT" git "${c[@]}" -c "remote.$n.url=$u" \
        fetch -q "$n" "+refs/heads/$BRANCH:refs/remotes/$REMOTE/$BRANCH" 2>&1 < /dev/null 8>&-) || { echo "$m"; return 1; }
    x=$(git rev-parse -q --verify "refs/remotes/$REMOTE/$BRANCH^{commit}") || { echo "no $REMOTE/$BRANCH was fetched"; return 1; }
    ! git merge-base --is-ancestor "$x" "$at" || continue
    m=$(locked remerge "$at") || { echo "$m"; return 1; }
    at=$m
  done <<<"$us"
  [ "$at" != "$1" ] || { echo "main already holds $REMOTE/$BRANCH ($x)"; return 1; }
}
# One of main's commit hooks, as `git commit` runs it, on the index and repository the environment names (a landing's
# and a merge's private index): `git hook run --ignore-missing`. Git before 2.36 (Ubuntu 22.04's 2.34) has no `git
# hook` (`git hook -h` exits 129 where it is there), so the hook is run here as git runs it: from the hooks folder
# (`git rev-parse --git-path hooks`: core.hooksPath when set, else the repository's hooks), in the top of the work
# tree, with no stdin and without the loop's run lock (fd 8, as git() in conveyor.sh), only when it is a file that can
# be run. Exits as the hook does, 0 when there is none.
commithook() { # <hook name> [the hook's arguments]
  git hook -h >/dev/null 2>&1
  [ $? != 129 ] || { git hook run --ignore-missing "$1" -- "${@:2}"; return; }
  ( t=$(git rev-parse --show-toplevel) && cd "$t" && h=$(git rev-parse --git-path "hooks/$1") || exit 1
    [ -f "$h" ] && [ -x "$h" ] || exit 0
    exec "$h" "${@:2}" < /dev/null 8>&- )
}
# The merge a refused push needs, under the lock (landings move main under it too): the remote's main as just
# fetched, merged into the commit that was pushed. Only a merge git makes with no conflict (merge-tree) is taken;
# main gets it as landings get theirs: its tree is in a private index, main's commit hooks judge that index and the
# message (a merge they refuse, or change, is not made), the commit is made beside the checkout, the checkout gets its
# diff, and main moves by compare-and-swap from the commit that was pushed. Prints the merge commit, or why there is none.
remerge() { # <the commit that was pushed>
  local x t m err f=$CARDS/push.merge
  x=$(git rev-parse -q --verify "refs/remotes/$REMOTE/$BRANCH^{commit}") || { echo "no $REMOTE/$BRANCH was fetched"; return 1; }
  ! git merge-base --is-ancestor "$x" "$1" || { echo "main already holds $REMOTE/$BRANCH ($x)"; return 1; }
  t=$(git merge-tree --write-tree --name-only "$1" "$x" 2>&1) || { echo "$REMOTE/$BRANCH ($x) does not merge with main ($1): ${t#*$'\n'}"; return 1; }
  [ "$(git symbolic-ref -q HEAD)" = "refs/heads/$BRANCH" ] && [ "$(git rev-parse "refs/heads/$BRANCH")" = "$1" ] || { echo "main moved during the push, or its checkout is not on the $BRANCH branch"; return 1; }
  printf '%s\n' "Merge $REMOTE/$BRANCH into $BRANCH" > "$f.msg" && rm -f "$f.index" && GIT_INDEX_FILE="$f.index" git read-tree "$t" || { echo "cannot make the merge's index"; return 1; }
  err=$(export GIT_INDEX_FILE="$f.index"; commithook pre-commit 2>&1 && commithook commit-msg "$f.msg" 2>&1) || { echo "commit of the merge refused: ${err:0:600}"; return 1; }
  [ "$(GIT_INDEX_FILE="$f.index" git write-tree)" = "$t" ] || { echo "main's hooks changed what the merge would commit; it needs $OWNER"; return 1; }
  m=$(git commit-tree "$t" -p "$1" -p "$x" -F "$f.msg" 2>&1) || { echo "cannot make the merge commit: $m"; return 1; }
  git diff --quiet "$1" "$m" || err=$(git diff --binary --no-renames "$1" "$m" | git apply --index 2>&1) || { echo "the merge does not apply to main's checkout: $err"; return 1; }
  git update-ref -m "conveyor merge of $REMOTE/$BRANCH" "refs/heads/$BRANCH" "$m" "$1" || { echo "main moved during the merge; its change is left in main's checkout for $OWNER to sort out"; return 1; }
  echo "$m"
}
# The push in progress, for health to read: this push job's pid, when it began and the commit it pushes. push()
# clears it when it ends; one left by a push that was killed names a pid that is gone, and health shows it stale.
# The commit of the last push that worked, when it went to the pack's remote and to the branch Land as pushes to
# (pushto(): the pack's branch, or LANDING): a push to another one says nothing of what this one holds.
pushed() { local s r b; read -r s r b 2>/dev/null < "$PUSHED" && [ "$r" = "$REMOTE" ] && [ "$b" = "$(pushto)" ] && echo "$s"; }
# "<card> <issue> <sha>" of each landed card with no pushed line whose commit is in <commit> and not in <not...>.
pushcards() { # <commit> <not...>
  jq -rs --rawfile in <(git rev-list "$1" --not "${@:2}" 2>/dev/null) '($in | split("\n") | map(select(. != "")) | INDEX(.)) as $in
    | map(select(.step == "pushed") | .card) as $have | .[] | select(.step == "landed" and $in[.sha | strings] and (.card | IN($have[]) | not)) | "\(.card) \(.issue) \(.sha)"' < <(stdb ask lines cards)
}
# The pushed lines owed with no push (issue 3153): a push that failed after its commit reached the remote (Land as pr:
# the update of the pull request failed) writes no pushed line, and once the commit reaches the remote's default branch
# another way (the pull request merged on GitHub) no push is owed for it. Each landed card with no pushed line whose
# commit the remote's default branch holds, as last fetched, and the last push that worked (pushed()) does not gets a
# pushed line with no push: {sha, head: that branch's commit (no push's head)}, with Land as pr the pull request from
# LANDING that merged it (pr): of GitHub's merged ones, the first merged whose merge commit holds the card's commit, not
# the one $LANDPR names (a push that failed at the pull request left it naming an older one); no pr when none does.
# When pushed() names no commit (no push to that remote and branch has worked yet), each such card in that branch's history is owed one: bug, the
# cards of a first push that failed at the pull request got no line, and Push now refused. Fails, writing none, when
# GitHub's merged pull requests cannot be read. Run under
# $PUSHED.lock (pushfirst(), pushfillnow()), as each writer of pushed lines is, so no card gets two. Prints how many it wrote.
pushfill() { # <Land as>
  local p='' r pr m='' q o a c n s k=0 got=()
  r=$(git rev-parse -q --verify "refs/remotes/$REMOTE/$BRANCH^{commit}" 2>/dev/null) || { echo 0; return 0; }
  if p=$(pushed); then
    p=$(git rev-parse -q --verify "$p^{commit}" 2>/dev/null) && [ -n "$(git rev-list -n 1 "$r" --not "$p" 2>/dev/null)" ] || { echo 0; return 0; }
  fi
  mapfile -t got < <(pushcards "$r" ${p:+"$p"})
  [ ${#got[@]} != 0 ] || { echo 0; return 0; }
  if [ "$1" = pr ]; then
    if _push_use_forge; then
      m=$(jq -cn --arg h "$LANDING" --arg b "$BRANCH" --argjson l "$PRLIST" '{state: "merged", head: $h, base: $b, limit: $l}' \
        | TRACKER_TIMEOUT=20 tracker_call forge.pr_list - 2>/dev/null)
    else
      m=$(gh_run --timeout 20 pr list --head "$LANDING" --base "$BRANCH" --state merged --limit "$PRLIST" --json number,mergedAt,mergeCommit,isCrossRepository 2>/dev/null)
    fi \
      && m=$(jq -r 'map(select(.isCrossRepository == false and (.mergeCommit.oid | strings))) | sort_by(.mergedAt)[] | "\(.number) \(.mergeCommit.oid)"' <<<"$m" 2>/dev/null) \
      || { echo "the merged pull requests from $LANDING could not be read" >&2; echo 0; return 1; }
  fi
  for a in "${got[@]}"; do
    read -r c n s <<<"$a"; pr=''
    while read -r q o; do [ -n "$o" ] && git merge-base --is-ancestor "$s" "$o" 2>/dev/null && { pr=$q; break; }; done <<<"$m"
    record "$c" "$n" pushed ok "{\"sha\":\"$s\",\"head\":\"$r\"${pr:+,\"pr\":$pr}}" && k=$((k + 1))
  done
  echo "$k"
}
# True when PR/MR, visibility, and post-merge close calls should route through the paired Forge/Tracker drivers.
_push_use_forge() {
  # Packs without a tracker block use the original gh landing path.
  declare -F tracker_call >/dev/null && jq -e 'has("tracker")' <<<"$PACK_T" >/dev/null
}
# Before a push (pushone()): the remote's default branch fetched (prfetch(): a pull request merged on GitHub puts
# landings there with no fetch here), then pushfill(). Succeeds, with pushone()'s pwhy set, when that branch holds the
# commit to push (<commit>, else main's) already: nothing is left to push. Fails with 2, pwhy set and nothing pushed,
# when pushfill() fails, or with Land as pr when the fetch fails (with main, the push goes on with that branch as last
# fetched: its pushed lines name no pull request): a push then would write the pushed lines of the cards a pull request
# merged on GitHub naming the push's own pull request (pushcards() lists them), and later fills skip them.
pushfirst() { # <Land as> [<commit>]
  local a e
  e=$(prfetch 2>&1) || [ "$1" != pr ] || { pwhy="$REMOTE/$BRANCH could not be fetched, so the cards a merged pull request holds are not known: $e"; echo "conveyor: $pwhy; nothing pushed" >&2; return 2; }
  e=$(pushfill "$1" 2>&1 > /dev/null) || { pwhy="the pushed lines of the cards $REMOTE/$BRANCH holds could not be written: ${e:-pushfill failed}"; echo "conveyor: $pwhy; nothing pushed" >&2; return 2; }
  a=$(git rev-parse -q --verify "${2:-refs/heads/$BRANCH}^{commit}" 2>/dev/null) && git merge-base --is-ancestor "$a" "refs/remotes/$REMOTE/$BRANCH" 2>/dev/null || return 1
  pwhy="$REMOTE/$BRANCH holds ${a:0:12} already"; echo "conveyor: $pwhy; nothing pushed" >&2
}
# pushfill() for the loop's push turn (pushturn()) and Push now (pushnow(), lib/fulltest.sh), when no push is owed:
# under $PUSHED.lock taken with no wait, so neither waits on a push that runs. Fails when the lock is held or Land as
# cannot be read; with 2 when pushfill() fails (GitHub's merged pull requests could not be read).
pushfillnow() {
  local lk la rc=0
  { exec {lk}>>"$PUSHED.lock"; } 2>/dev/null || return 1
  if flock -n "$lk" && la=$(landas); then pushfill "$la" {lk}>&- || rc=2; else rc=1; fi
  exec {lk}>&-; return $rc
}
# The rule "Land as" (docs/configuration.md): main, the push goes to the pack's branch; pr, it goes to LANDING, and one
# pull request from there into the pack's branch collects the cards (landpr()). The control record's landAs, else the
# pack's push.landAs. Fails when either cannot be read: a push to the wrong branch is not undone. Given the control
# record (pushrules(): read once with the push rule), it reads that one.
LANDING=conveyor/landing
landas() { local d x=${1:-}; packget push.landAs d && { [ -n "$x" ] || x=$(ctl 2>/dev/null); } && x=$(jq -er --arg d "$d" '.landAs // $d' <<<"$x" 2>/dev/null) && echo "$x"; }
pushto() { local la; la=$(landas) || return 1; if [ "$la" = pr ]; then echo "$LANDING"; else echo "$BRANCH"; fi; }
# The pull requests GitHub has open from LANDING into the pack's branch, as a JSON array of {number, url, sha}, newest
# first; or, when GitHub could not be asked, gh's error, and it fails. They are read through REST's pulls?head=
# {owner}:LANDING, which lists those from a branch of that name in any repository of the owner, so one from a fork of
# the owner's own is listed too: it is left out (and one whose fork is deleted, with no head repository), as Conveyor
# would edit or merge it with its own credentials. REST gives up to 100 a page. gh pr list (the merged ones, in
# prclosed()) lists 30 by default, so up to PRLIST are asked for: forks' pull requests newer than Conveyor's must not
# push it off the list.
PRLIST=200
landingprs() { # [seconds to wait for gh, default 60]
  local out b
  if _push_use_forge; then
    out=$(jq -cn --arg h "$LANDING" --arg b "$BRANCH" --argjson l "$PRLIST" '{state: "open", head: $h, base: $b, limit: $l}' \
      | TRACKER_TIMEOUT="${1:-60}" tracker_call forge.pr_list - 2>&1) \
      && jq -ce 'arrays | map(select(.isCrossRepository == false) | {number, url, sha: .headRefOid})' <<<"$out" 2>/dev/null \
      || { echo "$out"; return 1; }
    return
  fi
  b=$(jq -rn --arg b "$BRANCH" '$b | @uri') || return 1
  out=$(gh_run --timeout "${1:-60}" api "repos/{owner}/{repo}/pulls?head={owner}:$LANDING&base=$b&state=open&per_page=100" 2>&1) \
    && jq -ce 'arrays | map(select(.head.repo.full_name != null and .head.repo.full_name == .base.repo.full_name) | {number, url: .html_url, sha: .head.sha})' <<<"$out" 2>/dev/null \
    || { echo "$out"; return 1; }
}
# <text>: the landing pull request's text (landpr()) as it is posted. In a public repository, each line of card report text
# the privacy check flags is left out: gh_write would post nothing, and every push would stop at the pull request
# while the line stays in it (#2591). The card records keep the line whole. Each line is checked as gh_write checks
# the text: the <cards> and <state> folders so named, its string escapes decoded too (PRIVROW), the host's terms file.
# A card's heading line keeps its issue number, with "(no title)" for its title; any other line is made
# "  - (left out: the privacy check flags this line)". The first two lines (the title and the fixed line below it)
# are never changed: gh_write refuses a hit there, as before. A private repository's text (privmode()) is printed whole. Fails, with
# why, when the check could not be made.
prtext() { # <text>
  local mode terms t a hits
  if _push_use_forge; then mode=$(_forge_vis); else mode=$(privmode); fi
  [ "$mode" = public ] || { printf '%s\n' "$1"; return 0; }
  terms=$(termsfile)
  [ -n "$terms" ] || ! termsnamed || { echo "the host file's terms file cannot be read"; return 1; }
  ghnamed a "$1"
  t=$(mktemp) || { echo "no temporary file for the check"; return 1; }
  jq -Rr "$PRIVROW"' row' <<<"$a" > "$t" && hits=$(privhit "$t" "$terms") || { rm -f "$t"; echo "the privacy check failed"; return 1; }
  rm -f "$t"
  jq -Rrs --arg h "$hits" --arg kre "$TRACKER_KEY_RE" '[$h | split("\n")[] | select(. != "") | split(" ")[0] | tonumber] as $x
    | split("\n") | to_entries
    | map(if .key < 2 or (.key + 1 | IN($x[]) | not) then .value
          elif .value | startswith("## ") then (.value | capture("^(?<p>## ((#[0-9]+|" + $kre + ") )?)").p) + "(no title)"
          else "  - (left out: the privacy check flags this line)" end)
    | join("\n")' < <(printf '%s' "$1")
}
# The one pull request of Land as pr, from LANDING into the pack's branch: the open one is updated, and with none open
# (the first push, or the first after it was merged) one is opened. Its body is written whole at each push: every card
# in it, in landing order (the cards whose pushed line names it, and those still on LANDING of another one closed
# unmerged, then those this push carries), each with its
# issue reference (a card of no issue has none), title, card id, Done-when check with its D<n> lines (doneLines, each with
# its state), fix rounds, who pushed it with Push anyway ("Tests skipped by the owner" or "by the Foreman") and the tests it ran (each file, with the cases it selected of it; "skipped by the owner" when its Test step ended on skip-tests land); in its
# title, D<n> lines and unmet items a closing word's issue is named without its # (DWNOCLOSE, lib/dwopen.sh), so the merge closes only the Closes lines' issues. Prints the
# pull request's number, or why it failed. $LANDPR then names it, with its link, for the Board's Merge (prstate()).
landpr() { # <"card issue sha" of each card this push carries>...
  local n out text url car all forge=0 keyed=0 keyprefix='' keyfield='' rows keymap='{}' cid cnum ckey ctr entries=()
  out=$(landingprs) && n=$(jq -er '.[0].number // 0 | numbers' <<<"$out" 2>/dev/null) \
    || { echo "the open pull request from $LANDING could not be read: ${out:0:600}"; return 1; }
  url=$(jq -r '.[0].url // "" | strings' <<<"$out" 2>/dev/null)
  car=$(prcarried "$n") || { echo "$car"; return 1; }
  all=$(stdb ask lines cards 2>/dev/null) || all=''
  if _push_use_forge; then
    forge=1
    case $(_tracker_type) in
      linear) keyed=1; keyfield=tracker.team; packget tracker.team keyprefix 2>/dev/null || keyprefix='' ;;
      jira) keyed=1; keyfield=tracker.project; packget tracker.project keyprefix 2>/dev/null || keyprefix='' ;;
    esac
  fi
  rows=$(jq -rs --argjson n "$n" --argjson car "$car" '. as $all | $ARGS.positional as $new
    | (map(select(.step == "pushed" and $n != 0 and .pr == $n) | .card) + $car + $new) as $in
    | reduce (.[] | select(.step == "landed" and (.card | IN($in[])))) as $l ([]; if any(.[]; .card == $l.card) then . else . + [$l] end)
    | .[] | . as $l | ([$all[] | select(.card == $l.card) | .key // empty | strings | select(. != "")] | first // "") as $k
    | "\($l.card)\t\($l.issue)\t\($k)"' --args "${@%% *}" <<<"$all" 2>/dev/null) \
    || { echo "the pull request's body could not be made from the card records"; return 1; }
  while IFS=$'\t' read -r cid cnum ckey; do
    [ -n "$cid" ] && [ "$cnum" != 0 ] || continue
    if [ "$keyed" = 1 ] && [ -z "$ckey" ]; then
      [ -n "$keyprefix" ] && ckey="${keyprefix}-${cnum}" \
        || { echo "the pull request's body could not be made: no issue key for card $cid (issue $cnum) and $keyfield is not set"; return 1; }
    fi
    ctr=$(closetrailer "$cnum" "$ckey" 2>&1) || { echo "the pull request's body could not be made for card $cid: $ctr"; return 1; }
    entries+=("$cid"$'\t'"${ctr#* }"$'\t'"$ctr")
  done <<<"$rows"
  if [ ${#entries[@]} -gt 0 ]; then
    keymap=$(printf '%s\n' "${entries[@]}" | jq -cRs 'split("\n") | map(select(. != "") | split("\t") | {key: .[0], value: {ref: .[1], close: .[2]}}) | from_entries') \
      || { echo "the pull request's body could not be made from the card records"; return 1; }
  fi
  text=$(jq -rs --argjson n "$n" --arg b "$BRANCH" --argjson car "$car" --argjson forge "$forge" --argjson km "$keymap" --arg skip "$([ "${PUSHBY:-}" != anyway ] || echo "$ANYWAYWHO")" "$DWNOCLOSE"'. as $all | $ARGS.positional as $new
    | (map(select(.step == "pushed" and $n != 0 and .pr == $n) | .card) + $car + $new) as $in
    | reduce (.[] | select(.step == "landed" and (.card | IN($in[])))) as $l ([]; if any(.[]; .card == $l.card) then . else . + [$l] end)
    | "Conveyor: \(length) card\(if length == 1 then "" else "s" end) landed on \($b)",
      (if $forge == 1 then "Conveyor lands these cards on \($b) through this pull request, in the order they landed. Conveyor closes their issues after it merges." else "Conveyor lands these cards on \($b) through this pull request, in the order they landed. Merging it closes their issues." end), "",
      (.[] | . as $l | [$all[] | select(.card == $l.card)] as $c
        | ([$c[] | .title // empty | strings | select(. != "")] | first // "(no title)" | .[0:200] | noclose) as $t
        | ([$c[] | select(.doneWhen)] | last // null) as $dl | ($dl.doneWhen // null) as $d
        # The tests it ran: the outcome of its last test line that ran them (a line that reused an earlier pass names
        # none, and a later run that selected no file or no case ran none of them; a card with no run of a case shows
        # its last run), and the files and cases of all its runs: a later run runs only what changed, as the test cache
        # keeps the rest off it.
        | [$c[] | select(.step == "test" and (.reused | not))] as $r
        | (($r | map(select(.ended != "nothing selected" and .selected.files != 0 and .selected.cases != 0)) | last) // ($r | last)) as $x
        | "## \(if $l.issue != 0 then "\($km[$l.card].ref) " else "" end)\($t)", "",
          (if $l.issue != 0 then $km[$l.card].close else empty end),
          "- Card: `\($l.card)`",
          (if $d == null then "- Done when: not checked" else "- Done when: \($d.met) of \($d.items) met" end),
          ($dl.doneLines // [] | .[] | strings | "  - \(.[0:300] | noclose)"),
          ($d.failed // [] | .[] | "  - not met: \(.[0:300] | noclose)"),
          "- Fix rounds: \([$c[] | select(.step == "fix")] | length)",
          (([$c[] | select(.step == "pushed") | .testsSkipped // empty] | last) // (if $skip != "" and IN($l.card; $new[]) then $skip else empty end)
            | "- Before the push: Tests skipped by the \(.)"),
          (if $x.result == "skipped" and $x.skipped == "owner" then "- Tests: skipped by the owner"
           else (if ($l.reason // "" | startswith("Tests: landed with ")) then "- \($l.reason | noclose)"
                 elif $x == null then "- Tests: none ran"
                 else "- Tests: \($x.ended // $x.result)\($x.tests // {} | to_entries | map(select(.value != null) | ", \(.value) \(.key)") | join(""))" end),
             ([$r[] | (.ran // [] | arrays | .[] | strings), (.times, .clocks, .ranCases | objects | keys[])] | unique[]
               | . as $f | "  - `\($f)`\([$r[] | .ranCases | objects | .[$f] | arrays | .[] | strings] | unique
                 | if . == [] then "" else ": " + join(", ") end)") end), "")' --args "${@%% *}" <<<"$all") \
    || { echo "the pull request's body could not be made from the card records"; return 1; }
  text=$(prtext "$text") || { echo "the pull request's text could not be checked for privacy: $text"; return 1; }
  # The body goes to gh by file (--body-file -: gh_write writes stdin to a file, checks it for privacy as it checks a
  # --body text, and removes it): as one argument, a body over 131,072 bytes stops the command before it starts
  # ("Argument list too long", #3151).
  if _push_use_forge; then
    local title=${text%%$'\n'*} body=${text#*$'\n'} payload
    if [ "$n" = 0 ]; then
      payload=$(jq -cn --arg t "$title" --arg b "$body" --arg h "$LANDING" --arg base "$BRANCH" '{title: $t, body: $b, head: $h, base: $base}') \
        && out=$(printf '%s' "$payload" | tracker_write forge.pr_create - 2>&1) \
        && n=$(jq -er '.number | numbers | select(. >= 1)' <<<"$out" 2>/dev/null) \
        && url=$(jq -r '.url // "" | strings' <<<"$out" 2>/dev/null) \
        || { echo "the pull request could not be opened: ${out:0:600}"; return 1; }
    else
      payload=$(jq -cn --argjson n "$n" --arg t "$title" --arg b "$body" '{number: $n, title: $t, body: $b}') \
        && out=$(printf '%s' "$payload" | tracker_write forge.pr_edit - 2>&1) \
        || { echo "pull request #$n could not be updated: ${out:0:600}"; return 1; }
    fi
  elif [ "$n" = 0 ]; then
    out=$(printf '%s' "${text#*$'\n'}" | gh_write pr create --base "$BRANCH" --head "$LANDING" --title "${text%%$'\n'*}" --body-file - 2>&1) && url=$(tail -n 1 <<<"$out") && n=${url##*/pull/} && [[ $n =~ ^[1-9][0-9]*$ ]] \
      || { echo "the pull request could not be opened: ${out:0:600}"; return 1; }
  else
    out=$(printf '%s' "${text#*$'\n'}" | gh_write pr edit "$n" --title "${text%%$'\n'*}" --body-file - 2>&1) || { echo "pull request #$n could not be updated: ${out:0:600}"; return 1; }
  fi
  prstate "$n" '.url = (if $u == "" then .url else $u end) | .carried = $c' --arg u "$url" --argjson c "$car"
  echo "$n"
}
# The cards pushed into another pull request that was closed unmerged are on LANDING still, and pull request <n> merges
# them: those whose landing origin's default branch, fetched now, lacks (a merged one's cards it holds). Their pushed
# lines name the other one, whether <n> was opened after it closed (here or on GitHub) or reopened after a newer one
# closed, so <n> keeps them in $LANDPR's carried (prstate()), worked out anew at each push (landpr()) and each time
# GitHub's open one is not the one $LANDPR names (prsync()): the body, Merge's issues (mergeone()) and the Board's count
# (lib/views.sh health) read them from there. Prints them as a JSON array, or why they could not be read.
prcarried() { # <n, 0 for one not opened yet>
  local out car
  out=$(prfetch) && out=$(git rev-list "refs/heads/$BRANCH" --not "$out" 2>&1) \
    && car=$(stdb ask lines cards 2>/dev/null | jq -cs --argjson n "$1" --rawfile on <(printf '%s' "$out") '($on | split("\n") | map(select(. != "")) | INDEX(.)) as $on
      | [.[] | select(.step == "landed" and $on[.sha | strings]) | .card] as $l | [.[] | select(.step == "pushed" and (.pr | numbers) and .pr != $n and (.card | IN($l[]))) | .card] | unique') \
    || { echo "the cards of an earlier pull request could not be read: ${out:0:600}"; return 1; }
  echo "$car"
}
# The landing pull request as the Board and the Foreman see it (health's landingPr), in $LANDPR: {number, url (null
# when GitHub gave none), merge ({time, lastTried, by, sha, result: merged or refused, reason}: the last merge asked
# of it, else null; on a refusal matching the previous sha and by, time stays the first refusal's while lastTried moves),
# merged (when it was merged, here or on GitHub (prsync()), else null), closed (when GitHub showed it not open, merged or closed there, prsync(); else
# null), carried (the cards of another one closed unmerged that it holds, as the last push or sync found them, prcarried())}. A pull request of another number
# starts the file anew.
prstate() { # <number> <jq filter, with $t the time> [jq arguments]
  local x n=$1 f=$2
  shift 2
  x=$(jq -c 'objects' "$LANDPR" 2>/dev/null) || x=null
  jq -cn --argjson x "${x:-null}" --argjson n "$n" --arg t "$(clock)" "$@" \
    '(if $x.number == $n then $x else {number: $n, url: null, merge: null, merged: null} end) | '"$f" > "$LANDPR.new" 2>/dev/null \
    && mv -f "$LANDPR.new" "$LANDPR"
}
prtestedclear() {
  rm -f "$PUSHED.prtested.failed" || echo "conveyor: cannot clear failed pull request tests after the merge" >&2
}
# $LANDPR brought to GitHub's state (health() reads it, else `github` for `watch`): the pull request GitHub has open
# from LANDING is named there, with its link (one opened before $LANDPR was kept too), and with none open, the one it
# names as open is closed (merged or closed on GitHub, not here), so the Board shows no Merge for it, and merged, with
# GitHub's time, when GitHub shows it merged (closed unmerged, the one from LANDING merged on GitHub after that close is
# named merged instead, with its cards carried, at this sync or a later one); when a merge is observed and no release
# run holds RELHOLD, prmain() brings local $BRANCH to $REMOTE/$BRANCH. One open that $LANDPR does not name has its carried cards worked out
# (prcarried()). Skipped while a push or a merge holds the pull request lock (each writes $LANDPR itself), and when GitHub does not answer. With Land as main
# it still asks while $LANDPR names one open: a pull request left open when the rule changed is merged or closed on
# GitHub later, and the Board must not keep showing it.
prsync() {
  local lk out n u car merged=''
  [ "$(landas 2>/dev/null)" = pr ] || jq -e 'objects | .merged == null and .closed == null and (.number | type) == "number"' "$LANDPR" > /dev/null 2>&1 || return 0
  { exec {lk}>>"$LANDPR.lock"; } 2>/dev/null || return 0
  if flock -n "$lk"; then
    if out=$(landingprs 20 {lk}>&-) \
      && n=$(jq -er '.[0].number // 0 | numbers' <<<"$out" 2>/dev/null); then
      if [ "$n" != 0 ]; then u=$(jq -r '.[0].url // "" | strings' <<<"$out")
        # Another one than $LANDPR names (one reopened, or opened on GitHub): its carried cards are worked out now, as
        # the record starts anew; when they cannot be read, $LANDPR is left as it is, and the next sync tries again.
        car=keep; [ "$n" = "$(jq -r 'objects | .number' "$LANDPR" 2>/dev/null)" ] || car=$(prcarried "$n" {lk}>&-) \
          && prstate "$n" '.closed = null | .url = (if $u == "" then .url else $u end) | if $c == "keep" then . else .carried = ($c | fromjson) end' --arg u "$u" --arg c "$car"
      # One recorded closed unmerged is asked of again too: another from LANDING (one reopened) can merge after the
      # sync that saw the close.
      elif n=$(jq -er 'objects | select(.merged == null) | .number | numbers' "$LANDPR" 2>/dev/null); then
        prclosed "$n"
        [ -z "$merged" ] || prtestedclear
        if [ -n "$merged" ] && ! relheld; then
          out=$(prmain {lk}>&-) || echo "conveyor: $BRANCH here was not brought to $REMOTE/$BRANCH after the merge: $out" >&2
        fi
      fi
    fi
  fi
  exec {lk}>&-
}
# prsync() with none open from LANDING: pull request <n>, which $LANDPR names open or closed unmerged, brought to
# GitHub's state, under prsync()'s pull request lock (fd $lk, closed for each gh call). One merged on GitHub is merged here too,
# with GitHub's time, so health's landingMerged names it (lib/views.sh), and sets merged=1 for prsync() to call prmain().
# With a paired forge, also closes the tracker issues of the merged pull request. A lookup that fails (the host does not answer, or
# the card records cannot be read) leaves $LANDPR as it is, so the next sync asks again. One recorded closed is asked
# of again at each sync until a merge is found, and keeps the time it was first recorded closed.
prclosed() { # <n>
  local n=$1 out u c m=null car mn
  if _push_use_forge; then
    out=$(jq -cn --argjson n "$n" '{number: $n}' | TRACKER_TIMEOUT=20 tracker_call forge.pr_view - {lk}>&- 2>/dev/null)
  else
    out=$(gh_run --timeout 20 pr view "$n" --json state,mergedAt,closedAt {lk}>&- 2>/dev/null)
  fi \
    && jq -e 'objects | .state | strings' <<<"$out" > /dev/null 2>&1 || return 0
  u=$(jq -r 'select(.state == "MERGED") | .mergedAt // "" | strings' <<<"$out")
  # One closed unmerged, then another from LANDING (one reopened) merged on GitHub after that close, whether or not
  # syncs ran between them (one recorded closed is asked of again at each sync): that one is merged, and it held this one's cards (all on LANDING then) and those it carried, so $LANDPR
  # names it merged with them as its carried, and health's landingMerged names their issues. A fork's pull request from
  # a branch of the same name is not one from LANDING.
  if [ -z "$u" ] && c=$(jq -er '.closedAt | strings' <<<"$out" 2>/dev/null); then
    if _push_use_forge; then
      m=$(jq -cn --arg h "$LANDING" --arg b "$BRANCH" --argjson l "$PRLIST" '{state: "merged", head: $h, base: $b, limit: $l}' \
        | TRACKER_TIMEOUT=20 tracker_call forge.pr_list - {lk}>&- 2>/dev/null)
    else
      m=$(gh_run --timeout 20 pr list --head "$LANDING" --base "$BRANCH" --state merged --limit "$PRLIST" --json number,mergedAt,isCrossRepository {lk}>&- 2>/dev/null)
    fi \
      && m=$(jq -c --arg c "$c" 'arrays | map(select(.isCrossRepository == false and (.mergedAt | strings) >= $c)) | max_by(.mergedAt)
        | if . == null then . else {number, mergedAt} end' <<<"$m" 2>/dev/null) && [ -n "$m" ] || return 0
  fi
  if [ "$m" = null ]; then
    prstate "$n" '.closed = (.closed // $t) | .merged = (if $m == "" then null else $m end)' --arg m "$u" || return 0
    [ -z "$u" ] || { merged=1; ! _push_use_forge || _pr_close_issues "$n" {lk}>&- || :; }
    return
  fi
  car=$(stdb ask lines cards 2>/dev/null) && car=$(jq -cs --argjson n "$n" --slurpfile x "$LANDPR" \
    '[.[] | select(.step == "pushed" and .pr == $n) | .card] + ($x[0].carried // [] | arrays) | unique' <<<"$car" 2>/dev/null) || return 0
  mn=$(jq -r .number <<<"$m")
  prstate "$mn" '.closed = $t | .merged = $m | .carried = $c' --arg m "$(jq -r .mergedAt <<<"$m")" --argjson c "$car" \
    && { merged=1; ! _push_use_forge || _pr_close_issues "$mn" {lk}>&- || :; }
}
# Close the tracker issues of all cards pushed into or carried by pull request <n> (under the pull request lock).
_pr_close_issues() { # <pr number>
  local n=$1 rc=0 c i out st rows
  rows=$(stdb ask lines cards | jq -rs --argjson n "$n" --slurpfile pr "$LANDPR" '
    (if $pr[0].number == $n then $pr[0].carried // [] else error("wrong landing pull request") end) as $car
    | map(select(.step == "pushed" and (.pr == $n or (.card | IN($car[]))) and .issue != 0))
    | unique_by(.card) | .[] | "\(.card) \(.issue)"') \
    || { echo "conveyor: cannot read the cards to close issues for pull request #$n" >&2; return 1; }
  [ -n "$rows" ] || return 0
  while read -r c i; do
    if _push_use_forge; then
      if out=$(jq -cn --argjson i "$i" --arg cm "Closed by the merge of pull request #$n." '{number: $i, reason: "completed", comment: $cm}' | tracker_write close_issue - 2>&1); then
        record "$c" "$i" issue ok
      else
        rc=1; record "$c" "$i" issue fail "$(jq -cn --arg r "the merge of pull request #$n did not close the issue: ${out:0:600}" '{reason: $r}')"
        echo "conveyor: issue #$i was not closed after the merge: ${out:0:600}" >&2
      fi
      continue
    fi
    st=$(gh_run --timeout 20 issue view "$i" --json state 2>/dev/null | jq -r '.state // ""' 2>/dev/null) || st=''
    if [ "$st" = CLOSED ] || out=$(gh_write issue close "$i" --comment "Closed by the merge of pull request #$n." 2>&1 < /dev/null) \
      || [ "$(gh_run --timeout 20 issue view "$i" --json state 2>/dev/null | jq -r '.state // ""' 2>/dev/null)" = CLOSED ]; then record "$c" "$i" issue ok
    else rc=1; record "$c" "$i" issue fail "$(jq -cn --arg r "the merge of pull request #$n did not close the issue: ${out:0:600}" '{reason: $r}')"
      echo "conveyor: issue #$i was not closed after the merge: ${out:0:600}" >&2; fi
  done <<<"$rows"
  return $rc
}
# The rule "Merge PR" (docs/configuration.md): who merges the pull request of Land as pr. button (the default): only the
# owner, with the Board's Merge or `conveyor.sh pr merge`; release: `release` merges it before it tags; idle: the loop
# merges it when nothing is on the belt and nothing can be picked, once the push run passes on it (idlemerge()). The
# control record's prMerge, else the pack's push.prMerge. Fails when either cannot be read.
prmergerule() { local d x; packget push.prMerge d && x=$(ctl 2>/dev/null) && x=$(jq -er --arg d "$d" '.prMerge // $d' <<<"$x" 2>/dev/null) && echo "$x"; }
# The merge of the open pull request from LANDING, by <who> (button, release or idle), under the pull request lock.
# GitHub merges only the named head. With --merge it makes a merge commit, so main here takes origin's default branch as it is
# then (prmain()). The issues of the cards in it (those whose pushed line names it, and those it carried
# from one closed unmerged: $LANDPR's carried) that GitHub still shows open are
# closed, each with an issue line, and $LANDPR says merged: the next push opens a new pull request (landpr()). A merge
# GitHub refuses (checks, conflicts) leaves the pull request open, and $LANDPR's merge gives GitHub's reason. With none
# open and $LANDPR naming one merged, the owner's Merge (button) says that one is already merged, and exit is 0. Exit 2:
# no pull request is open (for button: and $LANDPR names none merged), or with <n> the open one is not <n>; 1: refused,
# or it could not be asked; 3: merged, but main, the engine or an issue was not brought in line
# after it (said on stderr). Idle's merge is not asked, and exit is 0, when idle no longer holds just before it (mergecall()).
# Exit 4: remote CI (push.ci) held a non-button, non-RELSKIP merge (no $LANDPR refusal written).
prmerge() { # <who> [<n> [<zone> [<tested head>]]]
  local lk rc
  { exec {lk}>>"$LANDPR.lock"; } 2>/dev/null && flock "$lk" || { echo "conveyor: the pull request lock could not be taken; nothing merged" >&2; return 1; }
  mergeone "$@" {lk}>&-; rc=$?; exec {lk}>&-; return $rc
}
mergeone() { # <who> [<n> [<zone> [<tested head>]]]
  local n out sha m mc c i st w rc=0 want=${2:-}
  # A read or merge GitHub's limit refused says first when the limit resets, in <zone>, the Board's (`conveyor.sh pr
  # merge --time`), as the owner can do nothing until then (ghresetsay(), lib/ghlimit.sh).
  out=$(landingprs) && n=$(jq -er '.[0].number // 0 | numbers' <<<"$out" 2>/dev/null) \
    || { ! ghlimited "$out" || ! w=$(ghresetsay "${3:-}" rest) || out="$w: $out"
      echo "conveyor: the open pull request from $LANDING could not be read: ${out:0:600}" >&2; return 1; }
  # With <n> (the Board's and the pane's Merge name the pull request their confirm showed), only that one is merged:
  # one opened after the confirm was drawn is not, nor is another one's merge said as done.
  if [ -n "$want" ] && [ "$n" != 0 ] && [ "$n" != "$want" ]; then
    echo "conveyor: pull request #$want is not the open one (#$n is); nothing merged" >&2; return 2
  fi
  # None open, and $LANDPR names one merged (a Merge clicked again before the Board saw the first one's merge): that is
  # said as done, with when, and by whom: our last merge of it, else GitHub (merged there, prsync()). Only for the
  # owner's Merge: release must merge the pull request it checked, and $LANDPR can still name an older one merged
  # while the one it checked was closed unmerged, so release (and idle) keep exit 2.
  if [ "$n" = 0 ]; then
    [ "$1" = button ] && m=$(jq -er --arg w "$want" 'objects | select((.number | numbers) and (.merged | strings) and ($w == "" or (.number | tostring) == $w)) | "pull request #\(.number) is already merged (\(.merged), by \(
      if .merge.result == "merged" then {button: "the Merge button", idle: "the loop", release: "the release"}[.merge.by | strings] // .merge.by else "GitHub" end))"' "$LANDPR" 2>/dev/null) \
      && { echo "conveyor: $m"; return 0; }
    echo "conveyor: no pull request from $LANDING into $BRANCH is open; nothing merged" >&2; return 2
  fi
  sha=$(jq -er '.[0].sha | strings | select(test("^[0-9a-f]{40}\\z"))' <<<"$out") \
    || { echo "conveyor: cannot read the head commit of pull request #$n; nothing merged" >&2; return 1; }
  # The remote can show the new head before git push returns. Its cards must be
  # recorded before we close their issues. Never wait here while holding LANDPR.lock.
  if [ "$sha" != "$(pushed)" ] && jq -e --arg s "$sha" '.sha == $s' "$PUSHING" >/dev/null 2>&1 &&
      ! ( flock -n 9 ) 9>>"$PUSHED.lock"; then
    echo "conveyor: the push of $sha is still recording its cards. Try Merge again when the push ends." >&2
    return 1
  fi
  if [ -n "${4:-}" ] && [ "$sha" != "$4" ]; then
    echo "conveyor: pull request #$n moved from tested commit $4 to $sha; nothing merged" >&2
    return 1
  fi
  if [ "$1" != button ] && ! { [ "$1" = release ] && [ -n "${RELSKIP:-}" ]; }; then
    local ci_rc=0 ci
    cienabled || ci_rc=$?
    if [ "$ci_rc" = 2 ]; then
      echo "conveyor: CI held merge of pull request #$n on ${sha:0:12}: remote CI configuration could not be read" >&2; return 4
    elif [ "$ci_rc" = 0 ]; then
      ci=$(cicheck "$sha")
      [ "$(jq -r .state <<<"$ci")" = green ] || { echo "conveyor: CI held merge of pull request #$n on ${sha:0:12}: $(cisay "$ci")" >&2; return 4; }
    fi
  fi
  # One $LANDPR does not name (reopened, or opened on GitHub, since the last push or sync) has its carried cards worked
  # out before the merge, while origin's default branch still lacks them: after it, their issues are closed too.
  [ "$n" = "$(jq -r 'objects | .number' "$LANDPR" 2>/dev/null)" ] || { c=$(prcarried "$n") && prstate "$n" '.carried = $c' --argjson c "$c"; } \
    || { echo "conveyor: pull request #$n was not merged, as the cards it carries could not be read: ${c:0:600}" >&2; return 1; }
  out=$(mergecall "$1" "$n" "$sha" 2>&1 < /dev/null); mc=$?
  [ "$mc" != 4 ] || return 0
  if [ "$mc" != 0 ]; then
    ! ghlimited "$out" || ! w=$(ghresetsay "${3:-}") || out="$w: $out"
    prstate "$n" '.merge = {time: (if .merge.result == "refused" and .merge.sha == $s and .merge.by == $w and (.merge.time | type) == "string" and .merge.time != "" then .merge.time else $t end), lastTried: $t, by: $w, sha: $s, result: "refused", reason: $r}' \
      --arg w "$1" --arg s "$sha" --arg r "$(tail -c 1200 <<<"${out:-gh gave no reason}")"
    echo "conveyor: GitHub refused the merge of pull request #$n, which stays open: ${out:0:600}" >&2; return 1
  fi
  prtestedclear
  prstate "$n" '.merged = $t | .merge = {time: $t, by: $w, sha: $s, result: "merged", reason: null}' --arg w "$1" --arg s "$sha"
  echo "conveyor: pull request #$n is merged into $REMOTE/$BRANCH"
  m=$(prmain) || { rc=3; echo "conveyor: $BRANCH here was not brought to $REMOTE/$BRANCH after the merge: $m" >&2; }
  # GitHub closes the issues the pull request names itself, seconds after the merge: a close it refuses as that one
  # landed after the first read is done when a second read finds the issue closed.
  _pr_close_issues "$n" || rc=3
  # The Board displays the last stdout line. Keep the merge result there.
  take merged >&2 || { rc=3; echo "conveyor: pull request #$n merged but the engine update failed" >&2; }
  return $rc
}
# GitHub's merge of pull request <n> for <who>. For idle, the rule, Land as, the card records and the queue are read
# again after gh_write()'s privacy check, under the card records lock, which is held until gh has ended (idlegate()):
# `control` (the rule, a hold, a release) and the pick take that lock, so each one either ends before that read, and
# stops the merge, or waits until GitHub's answer. A gh that has started can still be sending the merge, so the lock is
# kept over gh's wait, to gh_write()'s time limit: with every card closed, no card waits on it. The open issues are those read before (IDLEOPEN, idlenow()). The merge runs under the pull request lock
# (prmerge()), and idle's under the release hold too. Exit 4: idle no longer holds, or the lock could not
# be taken, and nothing was asked; any failure of the merge itself is 1, as gh's own exit 4 (sign-in needed) must read
# as a refusal.
mergecall() { # <who> <pull request> <head>
  local gate='' held='' payload
  [ "$1" != idle ] || gate=idlegate
  if _push_use_forge; then
    payload=$(jq -cn --argjson n "$2" --arg h "$3" '{number: $n, method: "merge", head: $h}') \
      && GHGATE=$gate tracker_write forge.pr_merge "$payload" && return 0
  else
    GHGATE=$gate gh_write pr merge "$2" --merge --match-head-commit "$3" && return 0
  fi
  [ -z "$held" ] || return 4
  return 1
}
# gh_write()'s GHGATE for idle's merge: the card records lock, left in GHGATEFD, and idle holds still under it
# (idlerule(), idlequeue()); else held, of mergecall(), is set.
idlegate() {
  recordsgate && idlerule && idlequeue && return 0
  held=1; return 1
}
# The remote's <branch>, fetched with the pack's push.env and the push time limit: prints its commit. Fails 2 when
# push.env cannot be read, 3 when the fetch fails (printing git's output), 4 when no such branch was fetched; each
# caller words its own reason.
remotefetch() { # <branch>
  local e err
  pushenv e || return 2
  err=$(GIT_TERMINAL_PROMPT=0 env "${e[@]}" timeout --kill-after=30 "$PUSH_TIMEOUT" git fetch -q "$REMOTE" "+refs/heads/$1:refs/remotes/$REMOTE/$1" 2>&1 < /dev/null 8>&-) \
    || { printf '%s' "$err"; return 3; }
  git rev-parse -q --verify "refs/remotes/$REMOTE/$1^{commit}" || return 4
}
# Origin's default branch, fetched with the pack's push.env: prints its commit, or why it could not be had.
prfetch() {
  local x rc=0
  x=$(remotefetch "$BRANCH") || rc=$?
  case $rc in
    0) echo "$x" ;;
    2) echo "push.env could not be read"; return 1 ;;
    3) echo "the fetch of $REMOTE/$BRANCH failed: ${x:0:600}"; return 1 ;;
    *) echo "no $REMOTE/$BRANCH was fetched"; return 1 ;;
  esac
}
# Whether the remote's LANDING, fetched as prfetch() fetches (remotefetch()), is at <sha>, the commit Land as pr just
# pushed (pushone()): the pull request is opened from there. Prints why when it is not, or cannot be read.
landingat() { # <sha>
  local x rc=0 w="could not read $REMOTE/$LANDING after the push"
  x=$(remotefetch "$LANDING") || rc=$?
  case $rc in
    0) ;;
    2) echo "$w: push.env could not be read"; return 1 ;;
    3) x=$(grep -m 1 . <<<"$x"); echo "$w: ${x:-git fetch failed with no output}"; return 1 ;;
    *) echo "$w: no $REMOTE/$LANDING was fetched"; return 1 ;;
  esac
  [ "$x" = "$1" ] || { echo "git push exited 0, but $REMOTE/$LANDING is at ${x:0:7}, not ${1:0:7}: the push did not reach the branch the pull request is opened from"; return 1; }
}
# Main here brought to origin's default branch after a merge (mergeone()), under the lock (landings move main under it
# too): a fast-forward when main has nothing origin lacks, the checkout given its diff and main moved by
# compare-and-swap; a merge when cards landed since the push (remerge()). Prints why it failed.
prmain() { local x; x=$(prfetch) || { echo "$x"; return 1; }; locked prff "$x"; }
prff() { # <origin's default branch, fetched>
  local at err
  at=$(git rev-parse -q --verify "refs/heads/$BRANCH^{commit}") || { echo "$BRANCH could not be read"; return 1; }
  ! git merge-base --is-ancestor "$1" "$at" || return 0
  if ! git merge-base --is-ancestor "$at" "$1"; then err=$(remerge "$at") || { echo "$err"; return 1; }; return 0; fi
  [ "$(git symbolic-ref -q HEAD)" = "refs/heads/$BRANCH" ] || { echo "main's checkout is not on the $BRANCH branch"; return 1; }
  git diff --quiet "$at" "$1" || err=$(git diff --binary --no-renames "$at" "$1" | git apply --index 2>&1) || { echo "$REMOTE/$BRANCH does not apply to main's checkout: $err"; return 1; }
  git update-ref -m "conveyor: $REMOTE/$BRANCH after the merge of the landing pull request" "refs/heads/$BRANCH" "$1" "$at" || { echo "$BRANCH moved meanwhile"; return 1; }
}
# Merge PR idle (prmergerule()): the loop calls it after an idle check that picked nothing, with no card of its own running.
# Under the push lock, it merges the open pull request (mergeone()) when no card in the card records is
# open, no push is owed (owed()), and the push run (pushtests()) passes on the commit LANDING holds: the test files
# changed by its landings (those since origin's default branch, fetched now) and those that failed before the last merge attempt, each alone, once a commit
# ($PUSHED.prtested). A run that fails goes to the main-fix card as a push's does and holds the merge until main moves
# (checkheld()); a merge GitHub refused is tried again after PUSH_RETRY seconds. The rule and the belt are read again
# after that run, which takes minutes, and once more just before GitHub's merge (mergecall()): a card the loop picked
# meanwhile, or the rule changed, holds the merge.
# Nothing merges while a release run is under way (relhold(), below): the next idle look tries again.
idlemerge() {
  local lk rc hk sha st ci_rc=0 ci
  idlenow || return 0
  if cienabled; then
    sha=$(pushed) && [ -n "$sha" ] || return 0
    if [[ ${PUSH_RETRY:-} =~ ^[1-9][0-9]*$ ]]; then
      st=$(_idle_prstate "$sha") || return 0
      [ "$st" != skip ] && [ "$st" != wait ] || return 0
      if [ "$st" = go ]; then
        ci=$(cicheck "$sha")
        [ "$(jq -r .state <<<"$ci")" = green ] || return 0
      fi
    fi
  else
    ci_rc=$?
    [ "$ci_rc" = 1 ] || return 1
  fi
  { exec {lk}>>"$PUSHED.lock"; } 2>/dev/null && flock "$lk" || return 1
  pushshut : || { exec {lk}>&-; return 1; } # push-stop may still clear the worktree the run before the merge uses
  holdtake; rc=$?
  [ $rc = 0 ] || { exec {lk}>&-; [ $rc = 1 ]; return; }
  hk=$RELHOLDFD
  idleone {lk}>&- {hk}>&-; rc=$?; exec {lk}>&- {hk}>&-; return $rc
}
# Merge PR idle holds now: the rule is idle, Land as pr, every card in the card records is closed (filed, landed,
# closed or blocked), and no open issue or no-issue card waits to be picked under the dry release limit (or, with
# IDLENOREL=1 from relbranch(), no ready no-issue card waits regardless of the release limit; idlequeue(): one released
# while the run before the merge ran has no card yet). Open issues or queue state that cannot be read hold the merge
# too. The open issues read are kept in IDLEOPEN, for the read again before the merge (mergecall()).
idlenow() {
  idlerule || return 1
  IDLEOPEN=$(openissues "$FIELDS" 2>/dev/null) && idlequeue
}
# The rule, Land as and the card records of idlenow(), with no call to GitHub.
idlerule() {
  [ "$(prmergerule 2>/dev/null)" = idle ] && [ "$(landas 2>/dev/null)" = pr ] || return 1
  stdb ask lines cards 2>/dev/null | jq -se "$CARDGROUPS"'
    | all(.[]; any(.[]; .step | IN("filed", "landed", "closed", "blocked")))' > /dev/null
}
# No issue of IDLEOPEN or unheld no-issue card of TACARDS waits to be picked under the dry release limit (when
# relbranch() sets IDLENOREL=1, the release limit still applies to upnext, while testpick checks TACARDS with no
# release limit), as the control record has it now. Fails closed if TACARDS, testpick, the release limit, queue or
# no-issue cards are unavailable or cannot be read.
idlequeue() {
  local rel u tc='[]' k='' trel=''
  [ -n "${TACARDS:-}" ] && declare -F testpick > /dev/null || return 1
  [ ! -e "$TACARDS" ] || tc=$(jq -ce '.cards | arrays' "$TACARDS" 2>/dev/null) || return 1
  rel=$(DRYPICK=1 rellimit "$IDLEOPEN" 2>/dev/null) || return 1
  u=$(RELONLY=$rel upnext "$IDLEOPEN" 2>/dev/null) && jq -e 'length == 0' <<<"$u" > /dev/null || return 1
  [ -n "${IDLENOREL:-}" ] || trel=$rel
  [ "$tc" = '[]' ] || { [ -n "$trel" ] && jq -e '.cards == []' <<<"$trel" > /dev/null 2>&1; } \
    || { k=$(LOCKHELD='' NOWCARDS='' TCKEPT='' TCKEEP='' RELONLY=$trel TCPROBE=1 testpick "$IDLEOPEN" 2>/dev/null) && [ -z "$k" ]; }
}
idlecard() {
  stdb ask lines cards | jq -rs 'map(select(.step == "landed")) | last // empty | "\(.card) \(.issue)"'
}
# Return the idle merge state from $LANDPR for <sha>: go, wait, skip, or bad:<raw>. Returns 1 when absent/unreadable.
_idle_prstate() { # <sha>
  jq -r --arg s "$1" --arg t "$(clock)" --argjson r "$PUSH_RETRY" '
    if type != "object" or .merged != null or .closed != null then "skip"
    elif .merge.result == "refused" and .merge.sha == $s then
      (if .merge.lastTried != null then .merge.lastTried else .merge.time end) as $raw
      | (if ($raw | type) == "string" then (try ($raw | fromdate) catch null) else null end) as $lt
      | if $lt == null then "bad:\($raw)"
        elif ($t | fromdate) - $lt < $r then "wait"
        else "go" end
    else "go" end' "$LANDPR" 2>/dev/null
}
idleone() {
  local sha c n x st rc=0
  sha=$(pushed) && [ -n "$sha" ] || return 0
  [[ ${PUSH_RETRY:-} =~ ^[1-9][0-9]*$ ]] || { echo "conveyor: Merge PR idle: PUSH_RETRY is missing or invalid (${PUSH_RETRY:-unset})" >&2; return 1; }
  st=$(_idle_prstate "$sha") || return 0
  case $st in
    go) ;;
    bad:*) echo "conveyor: Merge PR idle: unreadable merge refusal timestamp in $LANDPR (${st#bad:})" >&2; return 1 ;;
    *) return 0 ;;
  esac
  owed >/dev/null && return 0
  [ "$?" = 1 ] || return 1
  checkheld && return 0
  [ "$?" = 1 ] || return 1
  read -r c n < <(idlecard 2>/dev/null)
  [ -n "$c" ] || return 0
  x=$(prfetch) || { echo "conveyor: Merge PR idle: $x" >&2; return 1; }
  PUSHTESTED=$PUSHED.prtested pushtests "$c" "$n" "$sha" "$x" || return 1
  idlenow || return 0
  prmerge idle "" "" "$sha" || { rc=$?; [ "$rc" = 4 ] && return 0; return "$rc"; }
}
# The push record of push()'s push (pproc, its process; else this shell's) of <commit>, since now, at <stage>, with
# started, when the push began (pstart; else now), which a new stage leaves as it was, and base, the commits the remote
# held when it began (pushone()'s before), so its cards are known after $PUSHED moves and before their pushed lines: tests,
# the test files run before the push (pushtests()); retry, the files that failed there or in the hook (hookalone()) run
# again; ready, the push worktree, its dependencies and a test slot being got; hook, git push and its pre-push hook running; push, git push running with no hook (Push anyway, pushhookheld()); ended, git push
# failed and the push goes on to its end or to a next try; pushed, the remote holds the commit and the push ends.
# Before tests, worktree, choosing and checking name the preparation steps (pushupdate()).
# For push-stop (commands/push-stop.sh), push() adds its card and issue, by, procStarted (when pproc started, as ps says
# it) and job (its mark, CONVEYOR_PUSH_JOB). A record that cannot be written is removed: the old one would still name a
# stage in which push-stop ends the push.
pushing() { # <commit> <stage>
  local t=$PUSHING.$BASHPID
  rm -f "$t" && (umask 077 && jq -cn --argjson p "${pproc:-$BASHPID}" --arg s "$1" --arg g "$2" --arg l "${plog:-}" --arg st "${pstart:-}" --argjson job "${pushjob:-null}" '
    (now | todate) as $t | {pid:$p,since:$t,started:(if $st == "" then $t else $st end),sha:$s,stage:$g,base:$ARGS.positional}
    + (if $l == "" then {} else {log:$l} end) + $job' --args "${before[@]+"${before[@]}"}" > "$t") &&
    mv -f "$t" "$PUSHING" || { echo "conveyor: could not write $PUSHING for the stage $2" >&2; rm -f "$t" "$PUSHING"; }
}
# Did the push's pre-push hook exit non-zero? Read from git's trace2 events of the push (the file given): the first
# event is the push's own, and only its own children count (a check that runs git, or pushes in a test of its own,
# writes its events there too, under another session id). No file, or no such event: no. hookcode() prints the
# last such non-zero exit code (hooktimedout(), lib/pushrun.sh, reads the hook's timeout exit, 124), else nothing.
hookcode() { # <trace2 event file>
  jq -Rnr 'first(inputs | fromjson? | objects | .sid | strings) as $s
    | reduce (inputs | fromjson? | objects | select(.sid == $s)) as $e ({hooks: [], code: null};
        if $e.event == "child_start" and $e.child_class == "hook" and ($e.hook_name // ($e.argv[0] | tostring | split("/") | last)) == "pre-push" then .hooks += [$e.child_id]
        elif $e.event == "child_exit" and $e.code != 0 and (.hooks | index([$e.child_id])) != null then .code = ($e.code | tostring) else . end) | .code // empty' "$1" 2>/dev/null
}
hookfailed() { # <trace2 event file>
  local c
  c=$(hookcode "$1") && [ -n "$c" ]
}
# Whether the push's pre-push hook runs now, by the same events: git push sends nothing before it has read the hook's exit.
hookruns() { # <trace2 event file>
  jq -Rne 'first(inputs | fromjson? | objects | .sid | strings) as $s
    | reduce (inputs | fromjson? | objects | select(.sid == $s)) as $e ([];
        if $e.event == "child_start" and $e.child_class == "hook" and ($e.hook_name // ($e.argv[0] | tostring | split("/") | last)) == "pre-push" then . + [$e.child_id]
        elif $e.event == "child_exit" then . - [$e.child_id] else . end) | . != []' "$1" > /dev/null 2>&1
}
# The push line displays only the first failure. Older lines have only that name, cut at 100 for files.
PUSHMATCH='def pushmatch($p):
  ($p.failedChecks // [$p.check | strings]) as $keys
  | (.push.check | IN($keys[]))
    or any(.post.checks[]?; ("batch " + .) | IN($keys[]))
    or any(.cases[]?; (.file | strings | if $p.failedChecks then . else .[0:100] end) | IN($keys[]));'
# The last push failed its check (kind check) on the commit main is at now: the loop does not push again until main
# moves (a fix lands), for the check fails the same way on the same commit. A failure of the run before the push
# (pushtests()) holds it while the push check is on (pushcheck()), a file of Push anyway is due (pushskipdue(),
# lib/pushanyway.sh) or a landing still owes deferred checks. One of
# every test file (PUSHALL) holds it only while that run is still the one that runs (pushall()): once the owner picks
# changed and failed files, those run. Bug: that failure held the commit, so the run the owner picked never started.
# On a later tip, while the failed commit is unpushed, a fix card for a failed file or check that is on the belt holds
# the push too, and heldfix names it. Bug: an unrelated landing had the push run again beside that card (issue 4793).
checkheld() { # [batchcheck: a later tip waits for each open fix, one not picked yet or blocked too]
  local tip on=true all=true due
  tip=$(git rev-parse -q --verify "refs/heads/$BRANCH^{commit}") || return 1
  pushcheck || { due=$(pushskipdue "$tip") || return 2; [ -n "$due" ] || on=false; }
  pushall || all=false
  local held disabled='' cards c
  pushbatch || disabled=$PUSHBATCHFAIL
  heldfix=''
  held=$(recordask batchcheck "$tip" "$PUSHRAN " "$PUSHALL: " "$on" "$all" "$disabled" </dev/null) || { [ "$?" != 69 ] || return 69; return 2; }
  if [[ $held != "{"* ]]; then
    [ "$held" = true ]
    return
  fi
  local sha
  sha=$(jq -r '.sha // ""' <<<"$held") || return 2
  if [ -n "$sha" ]; then
    git merge-base --is-ancestor "$sha" "$tip" && ! atorigin "$sha" || return 1
  fi
  # A later failure may share an earlier entry, even when it has no entry of its own.
  if [ -e "$MAINRED" ]; then
    local entry landed changes paths=()
    redprune >/dev/null || return 2 # a failure main has dealt with since holds nothing (redpushdrop(), lib/redfix.sh)
    cards=$(jq -c --argjson p "$held" "$PUSHMATCH"'.reds[] | select(pushmatch($p))
      | {card, paths: [.cases[]? | select({cases:[.]} | pushmatch($p)) | .file, .files[]?, (.links // {} | keys[])]}' "$MAINRED") || return 2
    while IFS= read -r entry; do
      [ -n "$entry" ] || continue
      c=$(jq -r '.card // ""' <<<"$entry") || return 2
      if [ "${1:-}" != batchcheck ]; then
        [ -n "$c" ] && redlive "$c" </dev/null || continue
        heldfix=$c
        return 0
      fi
      redopen "$c" </dev/null || continue
      redlive "$c" </dev/null && return 0
      # Record order distinguishes a landing in the same second from one before the block.
      landed=$({ endedrecs && stdb ask lines cards </dev/null; } | jq -nr --arg c "$c" 'reduce inputs as $r (null;
        if $r.card == $c and $r.step == "blocked" then []
        elif . != null and $r.step == "landed" then . + [$r.sha] else . end) | .[]?') || return 2
      [ -n "$landed" ] || return 0
      mapfile -t paths < <(jq -r '.paths[]' <<<"$entry")
      [ ${#paths[@]} != 0 ] || return 0
      changes=$(git --literal-pathspecs rev-list --first-parent "$sha..$tip" -- "${paths[@]}") || return 2
      grep -Fxq -f <(printf '%s\n' "$landed") <<<"$changes" || return 0
    done <<<"$cards"
  fi
  # A hand commit changes the tip without changing the last landing (the retry key).
  [ "${1:-}" != batchcheck ] || [ -n "${triedwhy:-}" ] || batchretry=1
  return 1
}
# Verify files outside the run against the pushed commit, even if main has moved again.
pushkept() ( # <commit> <missing files>
  local wt=$CARDS/pushtest mode fc skip TC_CMD cardkey suitekey='' cachewhy='' f
  local -x CONVEYOR_DEPS_LINKS
  packget test.cache mode test.fileCommand fc || return 2
  [ "$mode" = manifest ] && [ -n "$fc" ] || return 1
  trap 'pushwt "$wt"' EXIT
  pushwt "$wt" "$1" || { echo "conveyor: cannot check kept passes at $1"; return 2; }
  pushkeys
  [ -z "$cachewhy" ] || { echo "conveyor: $cachewhy"; return 2; }
  while IFS= read -r f; do pushhit "$f" || return 1; done <<<"$2"
)
# A previous failure need not name the cards whose cases this push cleared.
pushfixes() { # <pushed commit>
  local cards c REDRAN missing rc=0
  cards=$(jq -r '.reds[] | select(.push == null and .post == null and (.cases | length) > 0)
    | .card | strings | select(length > 0)' "$MAINRED") || return 1
  while IFS= read -r c; do
    [ -n "$c" ] && redopen "$c" </dev/null && ! redlive "$c" </dev/null || continue
    REDRAN=$(redcases "$c") || { echo "conveyor: cannot read the cases of $c"; rc=1; continue; }
    missing=$(jq -r --slurpfile passed <(printf '%s' "$PUSHPASS") '
      [.[] | (.files[] // .file)] - $passed[0] | unique[]' <<<"$REDRAN") || { rc=1; continue; }
    if [ -n "$missing" ]; then
      pushkept "$1" "$missing" || { [ "$?" = 1 ] || rc=1; continue; }
    fi
    locked batchclose "$c" "$1" || rc=1
  done <<<"$cards"
  return "$rc"
}
# Under the records lock, leave a retried card or an entry with new failures alone.
batchclose() { # <blocked card> <pushed commit>
  local res
  redopen "$1" && ! redlive "$1" || return 0
  res=$(line "$1" 0 closed ok "$(jq -cn --arg s "$2" --argjson e "$(ending)" '{reason: "main passes its cases at \($s)"} + $e')") && redclosed "$1" "$res"
}
# Has the pack's remote this commit? Yes when the last push that worked to its branch, or that branch as last seen
# here, holds it.
atorigin() { # <sha>
  local at
  for at in "$(pushed)" "refs/remotes/$REMOTE/$BRANCH"; do
    [ -z "$at" ] || ! git merge-base --is-ancestor "$1" "$at" 2>/dev/null || return 0
  done
  return 1
}
# The commit release-prep's suite runs on (commands/release-prep.sh), after the remote's branch and tags are fetched:
# the remote's head of the pack's branch; with Land as pr and Merge PR release (prmergerule()), the head of LANDING
# while a pull request from it is open and it holds a commit the branch lacks, as `release` merges that pull request
# before it tags. Merge PR release falls back to the branch if it cannot fetch LANDING.
# With Land as pr and Merge PR idle, prep tries to merge first. With button,
# the owner merges. In either mode, prep returns 1 on a read error or prints the stop line and returns 2 if
# the branch still lacks landed commits.
relhead() { # [prep]
  local sha out rule n
  git fetch -q "$REMOTE" "+refs/heads/$BRANCH:refs/remotes/$REMOTE/$BRANCH" 'refs/tags/v*:refs/tags/v*' < /dev/null \
    && sha=$(git rev-parse -q --verify "refs/remotes/$REMOTE/$BRANCH^{commit}") \
    || { echo "conveyor: release-prep: $REMOTE/$BRANCH could not be read; nothing run" >&2; return 1; }
  rule=$(prmergerule 2>/dev/null) || rule=''
  { [ "$rule" = release ] || [ "${1:-}" = prep ]; } && [ "$(landas 2>/dev/null)" = pr ] || { echo "$sha"; return 0; }
  out=$(landingprs) || { echo "conveyor: the open pull request from $LANDING could not be read: ${out:0:600}" >&2; return 1; }
  n=$(jq -er 'if length == 0 then 0 else .[0].number | numbers end' <<<"$out") \
    || { echo "conveyor: release-prep: the pull request number for $LANDING could not be read; nothing run" >&2; return 1; }
  [ "$n" != 0 ] || { echo "$sha"; return 0; }
  if [ "$rule" = release ]; then
    if git fetch -q "$REMOTE" "+refs/heads/$LANDING:refs/remotes/$REMOTE/$LANDING" < /dev/null 2>/dev/null \
      && out=$(git rev-parse -q --verify "refs/remotes/$REMOTE/$LANDING^{commit}") && ! git merge-base --is-ancestor "$out" "$sha"; then
      sha=$out
    fi
    echo "$sha"; return 0
  fi
  relbranch "$sha" "$n" "$rule"
}
# Only release-prep passes idle to try a merge. Release checks the fetched branch without merging.
relbranch() { # <default branch commit> <pull request> [prep merge rule]
  local sha=$1 n=$2 head count card c i rc=0 err=''
  if ! head=$(remotefetch "$LANDING"); then
    err="$REMOTE/$LANDING could not be read"
  elif ! count=$(git rev-list --count "$sha..$head"); then
    err="could not count the commits in pull request #$n"
  fi
  if [ -n "$err" ]; then
    if [ "$#" = 2 ]; then
      echo "conveyor: release: refused, nothing tagged or released: $err" >&2
    else
      echo "conveyor: release-prep: $err; nothing run" >&2
    fi
    return 1
  fi
  [ "$count" != 0 ] || { echo "$sha"; return 0; }
  if [ "${3:-}" = idle ]; then
    local ci_rc=0 ci
    cienabled || ci_rc=$?
    if [ "$ci_rc" = 2 ]; then
      echo "conveyor: release-prep: the landing pull request #$n is held because remote CI configuration could not be read" >&2
      return 2
    elif [ "$ci_rc" = 0 ]; then
      ci=$(cicheck "$head")
      if [ "$(jq -r .state <<<"$ci")" != green ]; then
        echo "conveyor: release-prep: the landing pull request #$n is held by remote CI on ${head:0:12}: $(cisay "$ci")" >&2
        return 2
      fi
    fi
    # A push-stop may still clear the worktree the run before the merge uses (pushshut(), lib/pushrun.sh).
    if card=$(idlecard) && read -r c i <<<"$card" && IDLENOREL=1 idlenow && pushshut : \
      && PUSHTESTED=$PUSHED.prtested pushtests "$c" "$i" "$head" "$sha" >&2 && IDLENOREL=1 idlenow; then
      IDLENOREL=1 prmerge idle "$n" "" "$head" >&2 || rc=$?
      if { [ "$rc" = 0 ] || [ "$rc" = 3 ]; } && sha=$(prfetch) && git merge-base --is-ancestor "$head" "$sha"; then
        echo "$sha"; return 0
      fi
      if [ "$rc" = 4 ]; then
        echo "conveyor: release-prep: the landing pull request #$n is held by remote CI on ${head:0:12}; wait for checks to pass and run release-prep again" >&2
        return 2
      fi
    fi
  fi
  echo "conveyor: release-prep: the landing pull request #$n holds $count landed commits that $BRANCH on GitHub lacks; merge it (conveyor.sh pr merge) and run release-prep again" >&2
  return 2
}
# The release hold (issue 1076): from the start of release-prep to the end of release, but for the wait on the
# deployment test (reldeploy(), lib/reldeploy.sh), a release run holds RELHOLD alone (relhold()), and while it does no
# card lands on main (land(), lib/claim.sh) and nothing is pushed (push(), idlemerge()), so main does not move under the
# run's suite. A landing or a push holds RELLANDING shared for as long
# as it runs (holdtake(), with no wait), and the run, once it holds RELHOLD, takes RELLANDING alone too, so it starts
# only once the landings and pushes under way have ended; none starts after RELHOLD is taken, so a busy belt does not
# keep the run waiting. Each process of the run keeps the hold it inherited, and the run's end and a stop end them
# all: it is free once the run has ended in any way (released, failed, refused, stopped or killed). Both files are
# in the state folder, beside the push lock, so a landing leaves nothing in the cards folder.
RELHOLD=${STATE%/*}/release.hold
RELLANDING=${STATE%/*}/release.landing
# relhold <command name>: both, kept until this process ends, for release-prep and release (rellock()) and for the
# run release-run starts (releasego()). Its release-prep and release are told by CONVEYOR_RELEASE_HOLD (RELHOLD's
# path) that the run that started them holds it: they inherit it, and a second hold of their own would wait for ever.
# Both locks are asked of the inherited descriptors too, which answer at once when they hold them: one that is only
# open holds nothing, and waits here for the push or landing under way, as any other run.
# The run's version goes into RELHOLD before it is held, and so before the wait on the landings and pushes under way:
# the snapshot names the release the queue waits for from it while the hold is held (relwait(),
# pylib/snapshot/assemble.py), as the run's record names the release before (relstart() writes it after the wait).
# Written after the hold, a snapshot between the two read the hold held and the last run's version. Both callers
# hold the release lock here (rellock(), releasego()), so no other run writes the file or holds the hold meanwhile.
# RELHOLDFDS: the descriptors of the two, "<RELHOLD's> <RELLANDING's>", which release-run gives its commands in
# CONVEYOR_RELEASE_HOLD_FDS. They are one open file in every process of the run, so relholdlet() lets both go for the
# whole run (the wait on the deployment test, lib/reldeploy.sh), and relholdtake() takes them again for all of it.
RELHOLDFDS=''
relhold() { # <command name> <version>
  local h='' l=''
  [ "${CONVEYOR_RELEASE_HOLD:-}" != "$RELHOLD" ] || read -r h l <<<"${CONVEYOR_RELEASE_HOLD_FDS:-}"
  unset CONVEYOR_RELEASE_HOLD CONVEYOR_RELEASE_HOLD_FDS
  { p_fdis "$h" "$RELHOLD" && p_fdis "$l" "$RELLANDING"; } || { exec {h}>>"$RELHOLD" {l}>>"$RELLANDING"; } 2>/dev/null || { echo "conveyor: $1: the release hold could not be made; nothing run" >&2; return 1; }
  printf '%s\n' "$2" > "$RELHOLD" 2>/dev/null || :
  RELHOLDFDS="$h $l"
  relholdtake "$1" || { echo "conveyor: $1: the release hold could not be taken; nothing run" >&2; return 1; }
}
relholdtake() { # <command name>
  flock -x "${RELHOLDFDS% *}" || return 1
  flock -n -x "${RELHOLDFDS#* }" && return 0
  echo "conveyor: $1: a card lands on $BRANCH, or a push runs: the run starts once it ends"
  flock -x "${RELHOLDFDS#* }"
}
relholdlet() { flock -u "${RELHOLDFDS#* }" && flock -u "${RELHOLDFDS% *}"; }
# Wait outside the records lock. The fix runner needs that lock to land its own checked branch.
landturn() { # <arguments of land>
  local fd
  if [ -n "${LANDHEALSFIX:-}" ]; then locked land "$@"; return; fi
  exec {fd}>>"$HEALSFIX.turn" || { echo "cannot open the landing turn"; return 1; }
  if ! flock -n -s "$fd"; then
    # The next pick retries pending settings. No card exists yet to record a wait against.
    [ "$1" != pack-follow ] || return 0
    record "$1" "$2" start ok '{"of":"land","waitFor":"turn","healsFix":true}' &&
      flock -s "$fd" && record "$1" "$2" start ok '{"of":"land"}' ||
      { echo "cannot take the landing turn"; return 1; }
  fi
  locked land "$@" {fd}>&-
}
# A landing's or a push's share of RELLANDING, with no wait, while no release run holds RELHOLD (both read shared, so
# landings and pushes never stop each other): its descriptor in RELHOLDFD, for the caller to close as it ends.
# 1: a release run holds RELHOLD; 2: a file could not be made.
RELHOLDFD=''
holdtake() {
  local h
  RELHOLDFD=''
  { exec {RELHOLDFD}>>"$RELLANDING" {h}>>"$RELHOLD"; } 2>/dev/null || { RELHOLDFD=''; return 2; }
  flock -n -s "$RELHOLDFD" && flock -n -s "$h" && { exec {h}>&-; return 0; }
  exec {RELHOLDFD}>&- {h}>&-; RELHOLDFD=''; return 1
}
# Whether a release run holds RELHOLD now.
relheld() {
  local h rc=1
  { exec {h}>>"$RELHOLD"; } 2>/dev/null || return 1
  flock -n -s "$h" || rc=0
  exec {h}>&-; return $rc
}
# A card at its land step waits while a release run holds RELHOLD, its live record saying so ("waiting for the
# release", which the Board shows) and brought up to date as it waits, and <worktree>.idle standing, as for a red main
# (mainwait(), lib/mainred.sh). It goes on to land once the run has ended. Its wait opens with a start line of the land
# step marked as this wait (waitFor: release): the snapshot shows a card's live record only after a start line of its
# step, and stop (halt(), lib/runjobs.sh) ends a card that waits, as nothing of its landing has begun. The landing itself
# opens with its own start line (began(), card()), which holds the wait's seconds (waitnote() release).
releasewait() { # <card> <issue> <worktree>
  local at v ws
  relheld || return 0
  record "$1" "$2" start ok '{"of":"land","waitFor":"release"}'
  at=$(date -u +%FT%TZ) ws=$SECONDS
  while relheld; do
    # No version while run.json's run has ended, or its process has (a run killed before relend() leaves ended null):
    # the run that holds RELHOLD writes its own once it holds RELLANDING too (relstart()), and till then run.json is
    # the last run's (R286: the wait named that run's version).
    v=$(jq -r 'select(.ended == null and (.pid | numbers)) | "\(.pid)\t\(.version // "")"' "$CARDS/release/run.json" 2>/dev/null)
    kill -0 "${v%%$'\t'*}" 2>/dev/null && v=${v#*$'\t'} || v=''
    jq -cn --arg at "$at" --arg v "$v" '{step: "land", at: $at, last: (now | todate), turns: 0, files: {run: 0, of: null}, tests: null,
      action: "waiting for the release\(if $v == "" then "" else " of \($v)" end): no card lands on main until it ends"}' > "$3.live.tmp" 2>/dev/null && mv -f "$3.live.tmp" "$3.live"
    : > "$3.idle"; sleep "$LIVE"
  done
  rm -f "$3.live" "$3.idle"
  [ $((SECONDS - ws)) = 0 ] || waitnote "$1" release "$((SECONDS - ws))" || :
}
# The push that is owed, as "<time> <card> <issue> <sha>" of the last landing: its commit is in main and not at origin.
# None while the control record's rule "Push when a card lands" is off (rules.push: land only): the landed commits
# wait for the Board's Push landed (fulltest()) or Push now (pushnow()). A record that does not read keeps the push on.
# A landed line with no commit (a split part shut as done on main: partdone(), lib/partwait.sh) is no landing to push.
owed() {
  local o
  [ "$(ctl 2>/dev/null | jq -r '.rules.push')" != false ] || return 1
  o=$(recordask owed </dev/null) || { [ "$?" != 69 ] || return 69; return 2; }
  [ -n "$o" ] && git merge-base --is-ancestor "${o##* }" "refs/heads/$BRANCH" 2>/dev/null && ! atorigin "${o##* }" && echo "$o"
}
# Only status 1 means there is nothing to push. Leave the previous answer alone on failure.
readowed() {
  local answer
  answer=$(owed) || case $? in 1) ;; 69) return 69 ;; *) return 1 ;; esac
  # Keep the timestamp out of the saved retry and batch keys.
  read -r push_event owed <<<"$answer"
}
runpushed() { # [push held for a batch]
  local owed push_event
  readowed || return 1
  [ -n "$owed" ] || return 0
  echo "conveyor: main (${owed##* }) is not pushed$([ "$owed" = "${1:-}" ] && echo ": $PUSHBATCHWAIT" || echo '; the push line in the card records has the reason')" >&2
  return 1
}
# The rule Push after a combined test run (docs/configuration.md): the control record's rules.pushbatch is true. On, the
# loop pushes no landing until its run is due (batchdue(), pushturn()); then the landings since the last push go in one
# push, and the run before it (pushtests(), lib/pushrun.sh) runs on them all whether Test before a push is on or off.
# Off (the default, and a record that does not read), each landing is pushed as it comes.
pushbatch() { # [card: only defer work when automatic pushes are on too]
  ctl | jq -e --arg mode "${1:-}" '.rules | .pushbatch == true and ($mode != "card" or .push == true)' >/dev/null
}
# The run of the rule Push after a combined test run is due, as the control record's rules.pushbatchwhen says: a number
# of landings, when that many of the landings in main are not at origin (atorigin()); a UTC time of day (HH:MM), when
# one of them landed before that time last came (today's, once it has passed, else yesterday's), now as clock() has
# it. Flush early when idle. pushfixowed handles landed release fixes separately.
batchdue() {
  local w at=() a t due IDLEOPEN
  t=$(clock) || return 1
  w=$(ctl 2>/dev/null | jq -er '.rules.pushbatchwhen | select(type == "number" or type == "string")' 2>/dev/null) || return 1
  if [[ $w == *:* ]]; then
    batchdelay=$(jq -nr --arg now "$t" --arg w "$w" '
      (($now[0:11] + $w + ":00Z" | fromdate) - ($now | fromdate)) as $d
      | if $d > 0 then $d else $d + 86400 end') || return 1
  fi
  for a in "$(pushed)" "refs/remotes/$REMOTE/$BRANCH"; do
    [ -z "$a" ] || ! a=$(git rev-parse -q --verify "$a^{commit}" 2>/dev/null) || at+=("$a")
  done
  # Reset the loop's caught URG trap in a subshell before the pipeline starts.
  due=$(stdb ask lines cards | jq -sr --rawfile in <(git rev-list "refs/heads/$BRANCH" --not "${at[@]}" 2>/dev/null) \
    --arg w "$w" --arg now "$t" "$RELFIXJQ"'
    ($in | split("\n") | map(select(. != "") | {(.): true}) | add // {}) as $c
    | [.[] | select(.step == "landed" and (.sha | type) == "string" and $c[.sha])] as $l
    | (if $w | test("^[0-9]+$") then ($l | length) >= ($w | tonumber)
      else ($now[0:11] + $w + ":00Z") as $t | (if $t <= $now then $t else $t | fromdate - 86400 | todate end) as $last
        | any($l[]; .time < $last) end) as $due
    | if $due then "due"
      elif $l != [] and onbelt == [] then "idle" else "wait" end') || return 1
  [ "$due" = due ] || { [ "$due" = idle ] && IDLEOPEN=$(openissues "$FIELDS") && idlequeue; }
}
# The worker's push: with the pack read (nopack), no
# push running (pusher) and no restart wait left (new), the owed push (owed) is started beside the cards as a job, its pid
# in pusher, at once when it is not the one last tried (tried), else once PUSH_RETRY seconds have passed since that
# try (triedat); never while it failed its check on main's commit or a fix card for that failure runs (checkheld()).
# An owed push that it does not start, with no push running, is held: pushheld() records why, on each check. A last
# try that did not start (triedwhy, pushended(): a release run under way, the push lock) is named as that, not as a
# failure. With the pack unread no push is held: health reads the same pack and fails, saying why (commands/health.sh).
# With the rule Push after a combined test run on (pushbatch()), the owed push is held until its run is due
# (batchdue()), so the landings until then go in one push, after one run before it on them all. A finite run reads
# batchheld to explain why the push still waits. The landing of a push block's fix card
# (redfix.sh pushred(), or the main-fix card of a failed run before the push) is pushed at once all the same
# (pushfixowed()): the landings the block held wait for it (issue 1683), and so do the landed fix cards of a failed
# release once each fix card has landed, so `relfixes()` can restart the release (issue 3685). With no push owed and none running, the landed
# cards whose commits reached the remote's default branch with no push that worked get their pushed lines
# (pushfillnow(): issue 3153).
# pushcards excludes the history of the last successful push. No fetch can fill a gap there.
pushunpushed() {
  local ids p off
  # A subshell resets the loop's caught URG trap before bash 5.3 sets up the pipe. A signal during setup can
  # leave the parent waiting for the writer with the read end open. The pipe fills and the reader never starts.
  ids=$(stdb ask lines cards | jq -rs 'INDEX(.[] | select(.step == "pushed"); .card) as $have
    | .[] | select(.step == "landed" and $have[.card] == null) | .sha | strings | select(test("^([0-9a-f]{40}|[0-9a-f]{64})$"))') || return 1
  [ -n "$ids" ] || return 1
  p=$(pushed) || return 0
  # A commit missing locally may arrive with the fetch.
  off=$(git rev-list -1 --stdin "^$p" <<<"$ids") || return 0
  [ -n "$off" ]
}
# Fetches origin's default branch and fills missing pushed lines (pushfillnow()) when a landed card has none, at most
# once per IDLE seconds (fillat, cleared whenever a push starts so the worker right after a failed push always checks).
# Returns 0 when it fetched and checked (so a held owed push can re-check owed()), 1 when skipped.
pushfillturn() {
  pushunpushed || return 1
  if [ -z "${fillat:-}" ] || [ $((SECONDS - fillat)) -ge "${IDLE:-60}" ]; then
    fillat=$SECONDS
    ( prfetch > /dev/null 2>&1 || :; pushfillnow ) > /dev/null 2>&1 || :
    return 0
  fi
  ( pushfillnow ) > /dev/null 2>&1 || :
  return 1
}
PUSHRESTART='the push waits up to five minutes for the loop to restart on new code'
# The worker checks independently of the pick. Keep one deadline across landings and both pin checks.
pushrestart() {
  restartdue
  if [ -z "${new:-}" ]; then restartlimit=''; return 0; fi
  restartlimit=${restartlimit:-$((SECONDS + 300))}
  if (( SECONDS >= restartlimit )); then new=''; else deadline=$restartlimit; fi
}
# Whether the owed push waits as push-stop ended the last one ($PUSHSTOP): until PUSH_RETRY seconds after the stop while
# main is still at the commit that push had, with the caller's deadline set to that time. Once main has moved, it sets
# the caller's stopmoved, as the next push then starts at once. Fails with 1 when it does not wait, 2 when unread.
pushstopped() {
  local at sha tip left
  [ -e "$PUSHSTOP" ] || return 1
  read -r at sha < <(jq -er '"\(.time | fromdate) \(.sha | strings)"' "$PUSHSTOP") && tip=$(git rev-parse -q --verify "refs/heads/$BRANCH^{commit}") \
    || { echo "conveyor: the last stop of a push ($PUSHSTOP) or main could not be read" >&2; return 2; }
  [ "$sha" = "$tip" ] || { stopmoved=1; return 1; }
  left=$((at + PUSH_RETRY - EPOCHSECONDS))
  [ "$left" -gt 0 ] || return 1
  deadline=$((SECONDS + left))
}
pushturn() {
  local why='' c n batchdelay='' attempt='' status push_event check=checkheld batchretry='' heldfix='' stopmoved=''
  batchheld=''
  if [ -n "$pusher" ] || [ -n "$nopack" ]; then pushheld ""; return; fi
  readowed || { status=$?; pushstep=owed; return "$status"; }
  if [ -n "$owed" ]; then
    if [ -n "$new" ]; then why="$PUSHRESTART"
    elif pushbatch && check=batchcheck && ! batchdue && ! pushfixowed; then
      [ -z "$batchdelay" ] || deadline=$((SECONDS + batchdelay))
      why="$PUSHBATCHWAIT"
    elif checkheld "$check"; then
      why="its last push failed its check on main's commit; no push starts until main moves"
      [ -z "$heldfix" ] || why="its last push failed its check, and fix card $heldfix for it is running; no push starts until that card lands, closes or blocks"
      [ "$check" != batchcheck ] || why=$PUSHBATCHFIX
    elif status=$? && [ "$status" != 1 ]; then
      pushstep=checkheld
      return "$status"
    elif pushstopped; then
      why="its last push was stopped by push-stop; the next try waits for main to move or for the pack's pushRetry time"
    elif status=$? && [ "$status" != 1 ]; then
      pushstep=pushstopped
      return "$status"
    elif [ -z "$batchretry$stopmoved" ] && [ "$owed" = "$tried" ] && [ $((SECONDS - triedat)) -lt "$PUSH_RETRY" ]; then
      deadline=$((triedat + PUSH_RETRY))
      if [ -n "${triedwhy:-}" ]; then why="its last push did not start: $triedwhy; the next try waits for the pack's pushRetry time"
      else why="its last push failed; the next try waits for the pack's pushRetry time"; fi
    else
      # Both modes skip turn messages during a push. Publish before serve's last pin check.
      : > "$PUSHSTATE.busy" || { pushstep=busy; return 1; }
      if [ -n "${serve:-}" ]; then
        pushrestart
        if [ -n "$new" ]; then pushheld "$PUSHRESTART"; return; fi
      fi
      attempt=$owed
      fillat=''
      read -r c n _ <<<"$owed"
      rm -f "$PUSHLOOP" "$PUSHSTOP" || { pushstep=busy; return 1; }
      local push_choice=${EPOCHREALTIME/[.,]/}
      push "$c" "$n" & pusher=$!
    fi
    if [ -n "$why" ] && [ -z "$new" ] && pushfillturn; then
      readowed || { status=$?; pushstep=owed; return "$status"; }
      [ -n "$owed" ] || why=''
    fi
    if [ -n "$attempt" ]; then tried=$attempt; triedat=$SECONDS; triedwhy=''; fi
    [ "$why" != "$PUSHBATCHWAIT" ] || batchheld=$owed
  else
    pushfillturn || :
  fi
  pushheld "$why"
}
# Whether the landing of a push block's fix card, or of a landed fix card of a failed release waiting to restart
# ($CARDS/release/run.json: failed release-prep or release, ended, restarted null, waitStopped null, with non-empty fixes
# from run.json.fixes and live $TACARDS no-issue release fix cards via relfixlist() all landed), is in main and not at
# origin (atorigin()), for pushturn(). A push
# block's fix card is named by a push entry of $MAINRED (redfix.sh pushred()) or by an entry matching a failure
# of the last push. PUSHMATCH checks push checks, post checks as "batch <check>" and case files.
# Bug: fixes for failed files reported by pushtests() through mainred() waited for the batch rule.
# A transport failure (the remote could not be reached) is no line of that
# choice: it says nothing of the check, so the fix's landing is tried again after the pack's pushRetry time, not held
# for the batch. Bug: an immediate push of the fix that met no remote put it back on the batch schedule.
# When $CARDS/release/run.json is missing or unreadable (or non-empty $TACARDS is unreadable), the release branch falls
# back to $MAINRED alone.
pushfixowed() {
  local s rel=$CARDS/release/run.json r tc
  while read -r s; do
    [ -n "$s" ] && git merge-base --is-ancestor "$s" "refs/heads/$BRANCH" 2>/dev/null && ! atorigin "$s" && return 0
  done < <(
    stdb ask lines cards 2>/dev/null | jq -rs --slurpfile r <(jq -c '[.reds[]? | objects]' "$MAINRED" 2>/dev/null || echo '[]') "$PUSHMATCH"'
      ((map(select(.step == "push" and .kind != "transport" and .result != "stopped")) | last | select(.result == "fail" and .kind == "check")) // {}) as $p
      | [($r[0] // [])[] | select(.push != null or pushmatch($p)) | .card | strings] as $c
      | .[] | select(.step == "landed" and (.card | IN($c[])) and (.sha | type) == "string") | .sha' 2>/dev/null
    if [ -e "$rel" ] && r=$(jq -ce 'objects
      | select(.kind == "release" and (.step | IN("release-prep", "release")) and .state == "failed"
        and (.version | type) == "string" and .version != ""
        and (.ended | type) == "string" and .restarted == null and .waitStopped == null
        and (.fixes == null or ((.fixes | type) == "array" and all(.fixes[]; type == "object"))))
      | {version, since: (.since // .ended), ended, fixes: (.fixes // [])}' "$rel" 2>/dev/null); then
      if tc=$(reltacards 2>/dev/null); then
        { endedrecs 2>/dev/null; printf '\n'; stdb ask lines cards 2>/dev/null; } | jq -Rnr --argjson r "$r" --slurpfile t <(printf '%s' "$tc") "$RELFIXJQ"'
          [inputs | fromjson? | objects] as $c
          | ([] | relfixlist($r.version; $r.since; ""; $c; $t[0] // []; ($r.fixes // []))) as $live
          | ([$live[] | .card, (.ids // [] | arrays | .[]) | strings]) as $live_ids
          | ([($r.fixes // [])[] | select(.issue != null)]
            + [($r.fixes // [])[] | select(.issue == null and (any(.card, (.ids // [] | arrays | .[]) | strings; IN($live_ids[])) | not))]
            + $live) as $fx
          | select(($fx | length) > 0 and all($fx[]; .state == "landed"))
          | ($fx | map(.issue | numbers | select(. > 0))) as $l
          | ($fx | map(.card, (.ids // [] | arrays | .[]) | strings)) as $k
          | $c[]
          | select(.step == "landed" and (.sha | type) == "string" and .sha != ""
            and (((.issue | type) == "number" and (.issue | IN($l[]))) or ((.card | type) == "string" and (.card | IN($k[])))))
          | .sha'
      fi
    fi
  )
  return 1
}
# Save a wall time across exec. Within a worker the retry rule uses the shell's elapsed seconds.
pushsave() {
  jq -cn --arg tried "$tried" --argjson at "$((EPOCHSECONDS - SECONDS + triedat))" --arg why "$triedwhy" --arg batch "$batchheld" \
    '{tried:$tried,triedat:$at,triedwhy:$why,batchheld:$batch}' > "$PUSHSTATE.new" && mv -f "$PUSHSTATE.new" "$PUSHSTATE"
}
pushread() {
  [ -e "$PUSHSTATE" ] || return 0
  # A fetch refusal can span several lines. Only NUL cannot occur in a shell string.
  { IFS= read -r -d '' tried && IFS= read -r -d '' triedat && IFS= read -r -d '' triedwhy && IFS= read -r -d '' batchheld; } \
    < <(jq -sj 'if length == 1 and (.[0] | (.triedat | type == "number" and floor == . and . >= 0 and . < 1e12)
      and ([.tried,.triedwhy,.batchheld] | all(type == "string" and index("\u0000") == null))
      and ([.tried,.batchheld] | all(contains("\n") | not)))
    then .[0] | (.tried,.triedat,.triedwhy,.batchheld) | ., "\u0000" else error("invalid push worker state") end' "$PUSHSTATE") \
    || { echo "conveyor: cannot read $PUSHSTATE" >&2; return 1; }
  triedat=$((triedat - EPOCHSECONDS + SECONDS))
}
# No more push checks after this point. A trapped wake must not interrupt the join before exec.
pushjoin() {
  [ -n "${worker:-}" ] || return 0
  trap - URG WINCH
  # The record server can still signal during the last push. Both signals default to termination.
  trap '' USR1 USR2
  # Keep the native coprocess descriptor. Bash closes it in children, so our close delivers EOF.
  local output=${PUSHWORK[1]:-} failed=''
  if [ -n "$output" ]; then
    echo "$1" >&"$output" || failed=1
    exec {output}>&- || failed=1
  else
    failed=1
  fi
  if ! wait "$worker" || [ -n "$failed" ]; then
    echo "conveyor: the push worker failed" >&2
    return 1
  fi
  worker=''
}
# A timed read can consume part of a command. Keep it across idle checks and record retries.
pushmessage() {
  local part=''
  if IFS= read -r "$@" -u "$input" part; then
    msg=$partial$part
    partial=''
  elif [ "$?" -gt 128 ]; then
    partial+=$part
    msg=''
  else
    msg=finish
  fi
}
# One decision after the last card of a finite run. A restart instead drains the current push and stops.
pushworker() {
  local input msg=start partial='' marks last='' checked pusher='' tried='' triedat=0 triedwhy='' batchheld='' heldsha='' heldn=0 fillat=''
  local pushstep previous='' turnrc
  local deadline='' restartlimit='' heldwhy='' pushturnat=$EPOCHSECONDS
  # Keep the loop's record socket in the shell for stdb/checkred, not in push, deps, lint or hook subprocesses.
  export -n CONVEYOR_STDB_SOCK
  exec {input}<&0 </dev/null || return 1
  pushread || return 1
  while :; do
    if [ -n "${recorddir:-}" ] && [ -n "${CONVEYOR_STDB_SOCK:-}" ] && [ -e "$recorddir/direct" ]; then
      unset CONVEYOR_STDB_SOCK
    fi
    pushstep='' turnrc=0
    marks=$(p_mtimens "$STATE" "$CONTROL" "$PACK" "$PUSHLOOP" "$PUSHED" "$MAINRED" "$CARDS/release/run.json")
    # Only a new `turn` message counts toward health's three-check warning.
    if [[ $msg == turn\ * ]]; then
      pushturnat=${msg#turn }
      msg=''
      if [ -n "$heldsha" ]; then
        heldn=$((heldn + 1))
        pushheld "$heldwhy" || pushstep=save
      fi
    fi
    if [ -n "$previous$pushstep" ] || [ "$marks" != "$last" ] || [ -n "$msg" ] || [ $((SECONDS - checked)) -ge "$IDLE" ] \
      || { [ -n "$deadline" ] && [ "$SECONDS" -ge "$deadline" ]; }; then
      last=$marks checked=$SECONDS deadline=''
      # The worker can ask about pushes before the loop checks the latest records.
      if [ -z "$pushstep" ]; then
        if check; then
          packturn
          pushrestart
          pushturn || { turnrc=$?; pushstep=${pushstep:-save}; }
        else
          pushstep=check
        fi
      fi
      if [ -n "$pusher" ]; then
        wait "$pusher" || : # push writes the result, including a refusal, to PUSHLOOP
        pushended
        if [ -n "${recorddir:-}" ] && [ -f "$recorddir/pushturn" ]; then
          local busyat
          read -r busyat < "$recorddir/pushturn" || return 1
          if (( busyat > pushturnat )); then pushturnat=$busyat; fi
        fi
        last=''
        [ "$msg" = finish ] || msg=ended
      fi
      if [ -e "$PUSHSTATE.busy" ]; then rm -f "$PUSHSTATE.busy" || pushstep=busy; fi
      # Clear busy before waiting for the next `turn` message and retry even if no file changed.
      if [ "$turnrc" = 69 ] && [ "$pushstep" != busy ] && [ -n "${recorddir:-}" ] && [ "$msg" != finish ]; then
        last=''
        pushmessage
        [ "$msg" != stop ] || return 0
        continue
      fi
      if [ -z "$pushstep" ]; then pushsave || pushstep=save; fi
      if [ -n "$pushstep" ]; then
        [ "$msg" != finish ] || { echo "conveyor: the push worker's pass failed at $pushstep" >&2; return 1; }
        [ "$previous" = "$pushstep" ] || echo "conveyor: the push worker's pass failed at $pushstep; it tries again" >&2
        previous=$pushstep
        sleep 1
        if ! read -r -t 0 -u "$input"; then msg=''; continue; fi
      else
        previous=''
      fi
      [ "$msg" != finish ] || return 0
      # Check the newest landing immediately, unless the loop already sent a command.
      if [ "$msg" = ended ] && ! read -r -t 0 -u "$input"; then msg=wake; continue; fi
    fi
    pushmessage -t 1
    [ "$msg" != stop ] || return 0
  done
}
# The worker's decision for health(), kept between checks in heldsha and heldn.
# PUSHWAIT holds {pid, at: the last loop turn, sha: the owed commit that no push started (owed), held: <why>,
# turns: consecutive checks that held that commit}, sha and held null and turns 0 when no push waits.
pushheld() { # <why, or "" when no push is held>
  local s=''
  [ -z "$1" ] || s=${owed##* }
  if [ -z "$s" ]; then heldn=0; elif [ "$s" != "${heldsha:-}" ]; then heldn=1; fi
  heldsha=$s heldwhy=$1
  # No push held (most checks): the line has no text to quote, and the shell writes it with no jq.
  { if [ -z "$1" ]; then printf '{"pid":%d,"at":"%s","sha":null,"held":null,"turns":0}\n' "$$" "$(export TZ=UTC; printf '%(%Y-%m-%dT%H:%M:%SZ)T' "${pushturnat:-$EPOCHSECONDS}")"
    else jq -cn --argjson p "$$" --arg s "$s" --arg h "$1" --argjson n "$heldn" --argjson at "${pushturnat:-$EPOCHSECONDS}" \
      '{pid: $p, at: ($at | todate), sha: (if $s == "" then null else $s end), held: $h, turns: $n}'; fi; } \
    > "$PUSHWAIT.new" && mv -f "$PUSHWAIT.new" "$PUSHWAIT"
}
# The worker checks that the push job (pusher) has ended. push() clears its record ($PUSHING) as it
# ends; one its job left (the job was killed) stays, for health to show it stale, until the next push writes its own.
# As the job is found ended, the loop keeps why that push did not start (triedwhy, a global as heldsha is: empty when it
# started), read from the result it wrote ($PUSHLOOP, of the card tried): a Push now, or a full test run's refusal,
# writes $PUSHLAST alone, so it cannot replace that why. One that did not start as the push rule was off by then
# (PUSHRULEOFF, pushrules()) was no try: tried is cleared, so the first check after the rule is on again starts it at once.
# Bug: it waited for the pack's pushRetry time, though no push had gone; and read from $PUSHLAST, a Push now's result
# written before the loop's check hid that why.
# A push that push-stop ended has its result only once that command lets go of its lock (pushshut()).
pushended() {
  [ -z "$pusher" ] || p_jobruns "$pusher" && return 0
  pusher=''
  pushshut : || :
  triedwhy=$(jq -r --arg c "${tried%% *}" 'select(.by == "loop" and .card == $c and .started == false) | .why // empty' "$PUSHLOOP" 2>/dev/null) || triedwhy=''
  [ "$triedwhy" != "$PUSHRULEOFF" ] || tried='' triedwhy=''
}

# A card's worktree and the files beside it removed as the card ends, and the transcripts its Claude sessions kept
# (claudepurge(), on the account its worktree line names), first, while the worktree's real path can still be read,
# its OpenCode sessions (ocpurge(): the ids in <worktree>.ocids, deleted best-effort) and its agy conversations
# (agypurge(): the ids in <worktree>.agyids, cleaned best-effort).
# Remove any old mutation worktree and its files, including a saved reply from a previous engine version.
# It also removes the temporary checkout of the Before screenshots (<worktree>.shotbase, beforeshots()) and its mark,
# and the pictures of `conveyor.sh shots` with its run count and start/capture marks (<worktree>.shots.d/:
# commands/shots.sh, lib/mockup.sh; a killed run's scratch folder is removed by shots()'s trap), and the card's copies
# of the project's own rules (<worktree>.ownrules.*: leanown(), lib/buildprompt.sh). tidy() calls it, and so does
# block() where it keeps the worktree or the patch beside it.
mutclear() { tadrop "$1.mut" defer; git -C "$MAIN" worktree remove --force --force "$1.shotbase" 2>/dev/null; rm -rf "$1".mut.* "$1.mutreply" "$1.shotbase" "$1.shotbase.by" "$1.shots.d" "$1".ownrules.*; git -C "$MAIN" worktree prune 2>/dev/null; } # <worktree>
# The temporary checkouts of the Before screenshots (beforeshots()) whose capture no longer runs, at the loop's start
# and at each look (revive(), lib/run.sh): a block killed during the capture (the service stopped) leaves one, and no
# step of its card, already blocked, takes it away. Each names its capture's process (pid, start) in <checkout>.by,
# written before the checkout is made and removed after it goes: one whose process runs is left. A capture killed
# during `git worktree add` leaves git's lock on the checkout, and a single --force (and prune) leaves a locked one: two take it.
shotbasesweep() {
  local f p t n=0
  for f in "$CARDS"/*.shotbase "$CARDS"/*.shotbase.by; do
    f=${f%.by}; [ -e "$f" ] || [ -e "$f.by" ] || continue
    ! { read -r p t < "$f.by" && p_alive "$p" "$t"; } 2>/dev/null || continue
    git -C "$MAIN" worktree remove --force --force "$f" 2>/dev/null; rm -rf "$f" "$f.by"; n=1
  done
  [ "$n" = 0 ] || git -C "$MAIN" worktree prune 2>/dev/null; return 0
}
# With keep (block(), when its evidence could not move to the kept folder), the evidence that a retry reads and that
# tidy() would remove (.covered, .stabilised, .rerun, .keptat, .assumed, .docskept, .docsadvice, .bugproved) stays beside the worktree, as the reason says.
tidy() { # <worktree> [keep]
  rm -f "$1.awake" "$1.plan.md" "$1.lintfiles"
  [ -z "${kwp:-}" ] || warmoff "${1##*/}" # the card's keep-warm ping (kwp, lib/claudelast.sh) ends and its warm line is written before its <worktree>.warm goes below
  local a; if declare -F cardacctdirs >/dev/null; then while IFS= read -r a; do claudepurge "$1" "$a"; done < <(cardacctdirs "${1##*/}" "$1"); else a=$(cardacctdir "${1##*/}") && claudepurge "$1" "$a"; fi; ocpurge "$1"; agypurge "$1"; git worktree remove --force "$1" 2>/dev/null; mutclear "$1"; rm -f "$1".acct "$1".acct.lock "$1".events "$1".firsttry "$1".firsttry.new "$1".reviewed "$1".patch "$1".index "$1".msg "$1".review.new "$1".trust "$1".warm "$1".warm.out "$1".warm.live "$1".warm.again "$1".carried "$1".base "$1".live "$1".live.tmp "$1".live.act "$1".live.act.tmp "$1".live.act.r "$1".live.judge "$1".idle "$1".nocap "$1".waitlap "$1".capheld "$1".claim "$1".claim.new "$1".cpatch "$1".cpatch.new "$1".stack "$1".settings "$1".opencode.json "$1".donewhen "$1".dwreply "$1".assumed.new "$1".unfixed "$1".out.tried "$1".out.resumed "$1".out.prompt "$1".out.codex "$1".out.cxbase "$1".out.clbase "$1".out.agybase "$1".out.noout "$1".stalled "$1".claudelast "$1".claudelast.new "$1".ready "$1".ready.new "$1".ready.new.[0-9]* "$1".ready.lock "$1".batch "$1".batch.new "$1".bpatch "$1".lent "$1".batchtest "$1".batchfirst "$1".batchuncovered "$1".batchnoresult "$1".batchzerocase "$1".first "$1".rerun.new "$1".keptat.new "$1".linted "$1".whole "$1".fastfit "$1".passed "$1".bpass "$1".oldtimes "$1".timesrec "$1".pretest "$1".times "$1".reported "$1".report "$1".report.[0-9]* "$1".testlist "$1".testfiles "$1".limit "$1".uncovered "$1".tfixbase "$1".tfixafter "$1".tfixcases "$1".tfixpart "$1".tfixseen "$1".fitseen "$1".slow "$1".timed "$1".cpus "$1".clocks "$1".partial "$1".oldfiles "$1".before "$1".skiptests "$1".zerocase "$1".zerotests "$1".ownland "$1".mockup.html "$1".mockup.frames.txt "$1".gitconfig "$1".turnwait "$1".lintstop "$1".pushgate.ok "$1".pushgate.ok.tmp "$1".github.slot "$1".github.slot.new "$1".github.skip "$1".github.new; [ "${2:-}" = keep ] || rm -f "$1".covered "$1".stabilised "$1".rerun "$1".keptat "$1".assumed "$1".docskept "$1".docsadvice "$1".bugproved "$1".github; rm -rf "$1".attachments.d "$1".rv "$1".ochome "$1".batchtestlog "$1".covfirst "$1".checks "$1".briefs "$1".deps "$1".excerpts; }
# The project's screenshots of a blocked change, kept local for the Board: the images
# (PNG, JPEG, GIF, WebP) in the worktree folder the pack's review.screenshots names. With no images there,
# keepshots() runs the project's command if set. Each is copied to <kept>/shots named by
# its content (shotcopy()), the first SHOTS_MAX by path, none over SHOT_MAX bytes, with shots.json: {patch: the hash of
# the kept patch <kept>/<card>.patch, shots: [{file, caption: its path in the folder}]}. The Board shows them only
# while the card's kept patch is that one.
# An image not newer, to the nanosecond, than every file the change touches outside the folder, and every tracked file
# outside it, was made from an older patch of the card, before a later session changed it: it is left out. Tracked
# files count too, as a session that puts a file back as it was in HEAD drops it from the change but not from what the
# image shows. A file's time is the later of its mtime and its ctime, as a file moved away and back (git mv) keeps its
# mtime but not its ctime. Every folder that holds such a file counts too, as a folder moved away and back keeps the
# times of the files in it: only its own ctime and its parent's mtime change. A folder that holds the screenshot folder
# (the worktree's own among them) counts too, but an image may have its time: making the screenshot folder changed it,
# in the same clock tick as the first image. A later time there is a file added to or removed from it after the image,
# such as a file the card added and a later session removed, which no list names once it is gone; an ignored file
# made there after the image leaves the image out too. A file the change deletes is reckoned by the nearest folder that is still there, as removing it changed
# that folder's time. A folder outside the worktree (an absolute path, .., or a link
# out) gives none, and no link in it is followed. With no image, nothing is written.
SHOTS_MAX=8 SHOT_MAX=$((2 * 1024 * 1024))
# The pack's review.screenshots (main's pack, as packget reads it), a folder or {dir, command, before}: sets SHOTDIR
# to the folder and SHOTCMD to the command in mockup mode (After) or when before is true. Fails with no folder, or one that
# is an absolute path or holds a .. part.
shotsetting() {
  local v
  SHOTDIR='' SHOTCMD=''
  packget review.screenshots v 2>/dev/null && [ -n "$v" ] || return 1
  if [[ $v == '{'* ]] && jq -e 'type == "object"' <<<"$v" >/dev/null 2>&1; then
    { IFS= read -r -d '' SHOTDIR && IFS= read -r -d '' SHOTCMD; } < <(jq -j --arg use "${1:-}" '(.dir // ""), "\u0000", (if $use == "mockup" or .before == true then .command // "" else "" end), "\u0000"' <<<"$v") || return 1
  else SHOTDIR=$v; fi
  [ -n "$SHOTDIR" ] && [[ $SHOTDIR != /* && /$SHOTDIR/ != */../* ]]
}
# One image copied into <folder>, named by its content (git hash-object) and its extension in lower case (jpeg is
# jpg): prints that name. Fails for an image over SHOT_MAX bytes.
shotcopy() { # <image> <folder>
  local sz h ext
  read -r sz _ < <(p_stat "$1") && [ "$sz" -le "$SHOT_MAX" ] || return 1
  ext=$(tr '[:upper:]' '[:lower:]' <<<"${1##*.}"); [ "$ext" != jpeg ] || ext=jpg
  h=$(git hash-object -- "$1") && mkdir -p "$2" && cp "$1" "$2/$h.$ext" && printf '%s\n' "$h.$ext"
}
runshotcmd() { # <worktree>
  local t=${SHOT_TIMEOUT:-120}
  [[ $t =~ ^[0-9]+(\.[0-9]+)?$ && $t =~ [1-9] ]] || t=120
  (cd "$1" && timeout -k 10 "$t" bash -c "$SHOTCMD" </dev/null >/dev/null 2>&1)
}
keepshots() { # <worktree> <kept folder> <card>
  local dir wt s f fs=() ups=() newest=0 up=0 mt n=0 h list=() p i; local -A ds=()
  rm -rf "$2/shots"
  dir=$SHOTDIR
  if [ -n "$SHOTCMD" ]; then
    wt=$(cd "$1" && pwd -P) && s=$(p_realpath "$1/$dir") && [[ $s == "$wt"/* ]] || return 0
    if [ ! -d "$s" ] || ! IFS= read -r -d '' f < <(shotfind "$s"); then
      runshotcmd "$1" || return 0
    fi
  fi
  wt=$(cd "$1" && pwd -P) && s=$(cd "$1/$dir" 2>/dev/null && pwd -P) && [[ $s == "$wt"/* ]] || return 0
  mapfile -d '' -t fs < <(git -C "$1" diff --cached -z --name-only --no-renames -- . ":(exclude,literal)$dir"
    git -C "$1" ls-files -z -- . ":(exclude,literal)$dir")
  for i in "${!fs[@]}"; do
    p=${fs[i]}; while [ ! -e "$1/$p" ] && [ ! -L "$1/$p" ] && [ "$p" != . ]; do [[ $p == */* ]] && p=${p%/*} || p=.; done; fs[i]=$p
  done
  p=${s#"$wt"/}; while [[ $p == */* ]]; do p=${p%/*}; ds[$p]=0; done
  for p in "${fs[@]}"; do while [[ $p == */* ]]; do p=${p%/*}; [ -z "${ds[$p]-}" ] || break; ds[$p]=1; done; done
  ups=(.); for p in "${!ds[@]}"; do [ "${ds[$p]}" = 0 ] && ups+=("$p") || fs+=("$p"); done
  while read -r mt; do [ "$mt" -le "$newest" ] || newest=$mt; done < <(cd "$1" && for ((i = 0; i < ${#fs[@]}; i += 1000)); do p_mtimens "${fs[@]:i:1000}"; p_ctimens "${fs[@]:i:1000}"; done)
  while read -r mt; do [ "$mt" -le "$up" ] || up=$mt; done < <(cd "$1" && p_mtimens "${ups[@]}" && p_ctimens "${ups[@]}")
  while IFS= read -r -d '' f && [ "$n" -lt "$SHOTS_MAX" ]; do
    mt=$(p_mtimens "$f") && [ "$mt" -gt "$newest" ] && [ "$mt" -ge "$up" ] && h=$(shotcopy "$f" "$2/shots") || continue
    list+=("$h" "${f#"$s"/}"); n=$((n + 1))
  done < <(shotfind "$s")
  [ "$n" -gt 0 ] && p=$(git hash-object -- "$2/$3.patch") || return 0
  jq -cn --arg p "$p" '{patch: $p, shots: [$ARGS.positional | range(0; length; 2) as $i | {file: .[$i], caption: .[$i + 1][0:200]}]}' --args "${list[@]}" > "$2/shots/shots.json"
}
# The Before screenshots of a blocked card (keepshots() kept its After ones), when the pack's
# review.screenshots is {dir, command, before: true}: block() calls it after it releases the card's lock, as the
# command can run for a long time. The command is main's pack's (shotsetting()), never the card's. It runs with bash,
# under timeout (GNU's: p_path, lib/portable.sh) for SHOTS_CMD_TIMEOUT seconds (120 when not set), from the top of a
# temporary checkout of the card's base commit (<worktree>.shotbase, its dependencies linked by deps()), with dir
# removed first, so each image there is one the command made. Each one with the path in dir of a kept screenshot is
# copied beside it as shotcopy() names it, that screenshot's beforeFile, and shots.json gets baseCommit, the base
# commit. A capture that fails (the checkout, deps(), the command or its timeout) keeps the After screenshots alone,
# and shots.json gets beforeError, why, in place of baseCommit. A shots.json copied from an earlier card (keptshots())
# loses that card's Before screenshots first: they show that card's base. The checkout goes on every path; a block
# killed during the capture leaves it, with its mark <checkout>.by (this shell's pid and start), to shotbasesweep().
beforeshots() { # <worktree> <kept folder> <card>
  local j=$2/shots/shots.json b w=$1.shotbase t=${SHOTS_CMD_TIMEOUT:-120} o x=0 err='' wt='' s='' f c h list=() me
  local -A got=()
  shotsetting && [ -n "$SHOTCMD" ] && [ -r "$j" ] || return 0
  [[ $t =~ ^[0-9]+(\.[0-9]+)?$ ]] && [[ $t =~ [1-9] ]] || t=120
  b=$(cat "$2/$3.base" 2>/dev/null)
  git -C "$MAIN" worktree remove --force --force "$w" 2>/dev/null; rm -rf "$w"
  # The mark is whole before the checkout is made: shotbasesweep() never reads half of one, and so never takes a checkout in use.
  # With no mark, no checkout is made: the sweep would take it.
  me=$BASHPID
  if ! { o=$(p_started "$me") && printf '%s %s\n' "$me" "$o" > "$w.by.new" && mv -f "$w.by.new" "$w.by"; } 2>/dev/null; then
    rm -f "$w.by.new"; err="the Before screenshots were not taken: no mark of the capture could be written at $w.by"
  elif [ -z "$b" ] || ! git -C "$MAIN" worktree add -q --detach "$w" "$b" >/dev/null 2>&1; then err="the Before screenshots were not taken: no checkout of the base commit ${b:-(none kept)} could be made"
  elif ! o=$(deps "$w"); then err="the Before screenshots were not taken: the dependencies could not be linked: ${o:0:300}"
  elif ! wt=$(cd "$w" && pwd -P) || { [ -e "$w/$SHOTDIR" ] && ! s=$(cd -P "$w/$SHOTDIR/.." && pwd -P); } || [[ -n $s && $s != "$wt" && $s != "$wt"/* ]]; then
    # A link in the base commit's path to dir that leads out of the checkout: nothing outside it is removed.
    err="the Before screenshots were not taken: review.screenshots.dir leads out of the checkout of the base commit"
  else
    rm -rf "${w:?}/$SHOTDIR"; s=''
    o=$(cd "$w" && timeout -k 10 "$t" bash -c "$SHOTCMD" 2>&1 </dev/null) || x=$?
    if [ "$x" = 124 ] || [ "$x" = 137 ]; then err="the Before screenshots were not taken: review.screenshots.command did not end within $t seconds"
    elif [ "$x" != 0 ]; then err="the Before screenshots were not taken: review.screenshots.command failed (exit $x): $(tail -n 5 <<<"$o" | cut -c1-200)"
    elif wt=$(cd "$w" && pwd -P) && s=$(cd "$w/$SHOTDIR" 2>/dev/null && pwd -P) && [[ $s == "$wt"/* ]]; then
      while IFS= read -r -d '' f; do got[${f#"$s"/}]=$f; done < <(shotfind "$s")
    fi
  fi
  # A caption is cut at 200 characters: one that long may not be the whole path, so it is paired with nothing.
  while IFS= read -r -d '' c; do
    [ "${#c}" -lt 200 ] && [ -n "${got[$c]-}" ] && h=$(shotcopy "${got[$c]}" "$2/shots") || h=''
    list+=("$h")
  done < <(jq -j '.shots[] | "\(.caption)\u0000"' "$j")
  git -C "$MAIN" worktree remove --force "$w" 2>/dev/null; rm -rf "$w"; rm -f "$w.by"; git -C "$MAIN" worktree prune 2>/dev/null
  # The earlier Before images no entry names now.
  beforedrop "$2/shots" "${list[*]}" < "$j"
  jq -c --arg b "$b" --arg e "$err" 'del(.baseCommit, .beforeError) | .shots |= [to_entries[] | .key as $i | .value | del(.beforeFile)
      | if ($ARGS.positional[$i] // "") != "" then .beforeFile = $ARGS.positional[$i] else . end]
    | if $e == "" then .baseCommit = $b else .beforeError = $e[0:600] end' --args "${list[@]}" < "$j" > "$j.new" && mv -f "$j.new" "$j" || rm -f "$j.new"
}
# Whether two patch files (git diff --binary --no-renames), each made on a commit of main's, are the same change: they
# change the same files, and each file the later patch gives is the earlier patch's, brought onto the later commit by a
# three-way merge (git merge-file) with main's own change to that file between the two commits, its mode too (main's
# chmod under a patch that changes no mode is the later patch's mode; a chmod of the patch must be in both). The merge
# moves an edit only as main's change moves its lines, never to another place with the same lines around it (as git
# apply, which finds a hunk by its context, can), so an edit at another place is another change. Not the same when a
# patch or commit cannot be read, a patch does not apply to its commit, or a merge has a conflict (a binary file main changed has one).
samechange() { # <earlier patch> <the commit it was made on> <later patch> <the commit it was made on>
  local d r
  [ -s "$1" ] && [ -s "$3" ] && [ -n "$2" ] && [ -n "$4" ] && git -C "$MAIN" cat-file -e "$2^{commit}" 2>/dev/null \
    && git -C "$MAIN" cat-file -e "$4^{commit}" 2>/dev/null && d=$(mktemp -d) || return 1
  ( export GIT_LITERAL_PATHSPECS=1
    g() { git -C "$MAIN" "$@"; }
    ta=$(GIT_INDEX_FILE=$d/a g read-tree "$2" && GIT_INDEX_FILE=$d/a g apply --cached -- "$1" && GIT_INDEX_FILE=$d/a g write-tree) \
      && tb=$(GIT_INDEX_FILE=$d/b g read-tree "$4" && GIT_INDEX_FILE=$d/b g apply --cached -- "$3" && GIT_INDEX_FILE=$d/b g write-tree) \
      && [ -n "$ta" ] && [ -n "$tb" ] || exit 1
    # The same files changed (diff-tree lists them in path order).
    g diff-tree -r --name-only -z "$2" "$ta" > "$d/pa" && g diff-tree -r --name-only -z "$4" "$tb" > "$d/pb" && [ -s "$d/pa" ] \
      && cmp -s "$d/pa" "$d/pb" || exit 1
    while IFS= read -r -d '' p; do
      # Each entry is "<mode> <type> <id>", or nothing for a file the patch deletes.
      ea=$(g ls-tree "$ta" -- "$p") && eb=$(g ls-tree "$tb" -- "$p") && mo=$(g ls-tree "$2" -- "$p") && mt=$(g ls-tree "$4" -- "$p") || exit 1
      ea=${ea%%$'\t'*} eb=${eb%%$'\t'*} mo=${mo%%$'\t'*} mt=${mt%%$'\t'*}
      o=${mo##* } t=${mt##* } mo=${mo%% *} mt=${mt%% *} # the file's blob ids at the two commits, empty when it is not there
      [ -n "$ea$eb" ] || continue
      [ -n "$ea" ] && [ -n "$eb" ] || exit 1
      # The mode is merged as the content is: main's mode change to a file at both commits is the mode the later
      # patch gives when the earlier patch left the mode as it was; a mode change of the patch is the same one.
      ma=${ea%% *}
      if [ -n "$mo" ] && [ -n "$mt" ] && [ "$mo" != "$mt" ]; then
        if [ "$ma" = "$mo" ]; then ma=$mt; elif [ "$ma" != "$mt" ]; then exit 1; fi
      fi
      [ "${eb%% *}" = "$ma" ] || exit 1
      # Main did not change the file's contents between the two commits: the same change gives the same blob.
      if [ "$o" = "$t" ]; then [ "${ea##* }" = "${eb##* }" ] && continue; exit 1; fi
      # Main did change its contents: equal blobs are not enough, as the later patch may drop main's change, so the merge decides.
      { [ -z "$o" ] || g cat-file blob "$o"; } > "$d/o" && { [ -z "$t" ] || g cat-file blob "$t"; } > "$d/t" \
        && g cat-file blob "${ea##* }" > "$d/x" && g merge-file -p "$d/x" "$d/o" "$d/t" > "$d/m" 2>/dev/null \
        && [ "$(g hash-object -- "$d/m")" = "${eb##* }" ] || exit 1
    done < "$d/pa" )
  r=$?; rm -rf "$d"; return "$r"
}
# The screenshots a card kept, kept again for the card that resumed its kept patch: only when they were kept for that
# patch, and the new card's patch is the same change, brought onto its newer base (samechange()): a line added at
# another place, even one with the same lines around it, is another change. Its shots.json is tied to the new card's
# own patch. Its Before screenshots (beforeshots()) stay only when they show the new card's base commit: on a newer
# base, baseCommit, beforeError, each beforeFile and each image that is only a Before one go, as a capture may not
# run again (review.screenshots.before off), and they would show the earlier base as the new card's.
keptshots() { # <kept folder of the earlier card> <earlier card> <kept folder> <card>
  local b nb
  nb=$(cat "$3/$4.base" 2>/dev/null)
  [ -r "$1/shots/shots.json" ] && [ "$(jq -r .patch "$1/shots/shots.json" 2>/dev/null)" = "$(git hash-object -- "$1/$2.patch" 2>/dev/null)" ] \
    && samechange "$1/$2.patch" "$(cat "$1/$2.base" 2>/dev/null)" "$3/$4.patch" "$nb" || return 0
  rm -rf "$3/shots"
  cp -R "$1/shots" "$3/shots" && b=$(git hash-object -- "$3/$4.patch") \
    && jq -c --arg p "$b" --arg nb "$nb" '.patch = $p | if $nb != "" and .baseCommit == $nb then . else del(.baseCommit, .beforeError, .shots[]?.beforeFile) end' \
      "$1/shots/shots.json" > "$3/shots/shots.json" || { rm -rf "$3/shots"; return 0; }
  jq -c --arg nb "$nb" 'select($nb == "" or .baseCommit != $nb)' "$1/shots/shots.json" | beforedrop "$3/shots"
}
# The Before images of the shots.json on stdin that no After entry names, removed from <shots folder>, but for each
# one named in <kept> (a list split by spaces). A name not of shotcopy()'s form (a path) is no file of the folder.
beforedrop() { # <shots folder> [<kept>]
  local old
  while IFS= read -r old; do
    [[ $old =~ ^[0-9a-f]{40,64}\.(png|jpg|gif|webp)$ ]] && [[ " ${2-} " != *" $old "* ]] && rm -f "$1/$old" || :
  done < <(jq -r '[.shots[]?.beforeFile // empty] - [.shots[]?.file] | .[]' 2>/dev/null)
}
clean() { tidy "$1"; leftkeep "$1"; rm -f "$1".out "$1".out.first "$1".out.first-* "$1".outerr.first "$1".outerr.first-* "$1".out.unpriced "$1".reply.kept "$1".reply.kept-* "$1".err "$1".review "$1".test "$1".withdrawn "$1".fucards "$1".fulow "$1".outside "$1".effects "$1".outfiled "$1".commitonly "$1".approvals "$1".spent "$1".trailers "$1".waits "$1".waits.cap "$1".waits.cap.* "$1".hiddenseen "$1".refusals "$1".notes.json; rm -rf "$1".testlog "$1".rounds "$1".feedback; }
# The class of a failed build session (session()'s reason), for its blocked line (block()'s BLOCKCLASS) and the
# metrics: api error (refused, or no output, at each try, apitries()), stall (stalled twice, session1()), timeout (the time limit's
# exit 124, exitsaid()), else nothing: the metrics then read the class from the reason (blockclass, jq/metrics.jq:
# prompt too long, engine error, else session failed), as they read no change. A proof check is named where it blocks (cardbuild()).
failclass() { # <reason>
  case $1 in
    'the model API refused'*|'the model call returned no output'*) echo 'api error' ;;
    'stalled twice at '*) echo stall ;;
    'session failed (exit 124'*) echo timeout ;;
  esac
}
# The headline of a blocked card's comment (blockcomment()): why the card blocked, in words, read from the reason
# block() was given (its first line). The forms are those of the block() calls in lib/ (card.sh, cardland.sh,
# claim.sh, lint.sh, donewhen.sh, run.sh); a reason of no known form gets a general headline.
blockhead() { # <reason>
  local n
  case $1 in
    'the fix for '*' did not hold after '*)
      n=${1##* did not hold after }; n=${n%% *}
      if [[ $n =~ ^[0-9]+$ ]]; then echo "the review's fix did not hold after $n round$([ "$n" = 1 ] || echo s)"; else echo "the review's fix did not hold"; fi ;;
    *' is the last review and still holds a P0 finding'*) echo 'the last review still finds a P0 problem' ;;
    *' is the last review and still holds a privacy hit'*) echo "the last review still finds a privacy hit in the card's own change" ;;
    *' is the last review and still holds a P1 finding'*) echo 'the last review still finds a P1 problem after the fix round' ;;
    'review '*' is NO-GO with no finding to fix'*) echo 'the review said NO-GO but named no finding to fix' ;;
    'review '*' ended without one clear verdict'*) echo 'the review gave no clear verdict' ;;
    'review '*) echo 'the review step could not finish' ;;
    'the changed tests failed again after their '*' fix rounds'*)
      n=${1#the changed tests failed again after their }; echo "the tests failed after ${n%% *} fix rounds" ;;
    'the changed tests failed again the same way as before an earlier test-fix round'*)
      if [[ ${1%%$'\n'*} =~ ,\ after\ ([1-9][0-9]*)\ fix\ rounds? ]]; then
        n=${BASH_REMATCH[1]}; echo "the tests failed the same way after $n fix round$([ "$n" = 1 ] || echo s)"
      else echo 'the tests failed the same way as before an earlier fix round'; fi ;;
    'the changed tests gave no result'*) echo 'the tests gave no result' ;;
    'test: '*) echo 'the test step stopped the card' ;;
    'visible to customers or staff: needs '*) echo 'the change is visible to customers or staff, so it needs a yes' ;;
    'lint policy: needs '*) echo 'the change changes the lint policy, so it needs a yes' ;;
    'lint: '*) echo 'the lint check did not pass' ;;
    'rebase onto main conflicts: '*) echo 'the change conflicts with main' ;;
    'rebase: '*) echo 'the change could not be moved onto main' ;;
    *"$ASKSOWNER"*) echo 'the session has a question for the owner' ;;
    *"$NEEDSOWNER"*) echo "the session waits for the owner's decision" ;;
    'fix: '*) echo 'a fix session failed' ;;
    'build: '*) echo 'the build failed' ;;
    'brief: '*) echo 'the engine could not make the brief' ;;
    "$NODEPS"*) echo 'the engine could not link the dependencies' ;;
    'worktree: '*) echo 'the engine could not make the worktree' ;;
    "the project's checks failed again"*) echo "the project's checks failed after the fix session" ;;
    'the Done-when check failed again'*) echo 'the Done-when check failed after the fix session' ;;
    'a product check failed'*) echo 'a product check failed' ;;
    'its process was gone'*) echo "the card's process stopped" ;;
    'split for its size'*) echo 'the split for size did not finish' ;;
    'the session made no change'*) echo 'the session made no change' ;;
    'its process ended without a result in its '*' step'*)
      n=${1#its process ended without a result in its }; echo "the card's process ended in its ${n%% step*} step without a result" ;;
    'its process ended without a result'*) echo "the card's process ended without a result" ;;
    'the last review said NO-GO and named no finding to file'*) echo 'the last review said NO-GO but named no finding to file' ;;
    'the session said that main already fixes the issue'*) echo 'the engine could not check that main already fixes the issue' ;;
    'a commit trailer the pack requires is missing'*) echo 'a commit trailer that the pack requires is missing after the fix session' ;;
    "a changed file still does not parse"*) echo 'a changed file does not parse after the fix session' ;;
    'the card landed, but '* | 'the batch of the card landed, but '*) echo 'the card landed, but the engine could not finish its last step' ;;
    # The follow-up filer's failures (followups(), lib/followups.sh), as blocked lines written before cardland.sh filed
    # them after the landing give them (now "the card landed, but ...", above).
    'cannot '* | 'follow-up '* | 'a follow-up '* | 'the follow-up '* | 'a '*' finding could not be written to its list'*)
      echo "the engine could not file the review's follow-ups" ;;
    "the engine could not run the project's checks"*) echo "the engine could not run the project's checks" ;;
    'the engine could not '* | 'conveyor: the engine could not '* | 'the test links of '*) echo 'a step of the engine failed' ;;
    'shut by the owner'*) echo 'the owner shut the card' ;;
    # A reason of no known form gives its own cause: its first clause, cut at a word within 120 characters.
    *) n=${1%%[.:;(\[]*}; n=${n%"${n##*[![:space:]]}"}
      if [ ${#n} -gt 120 ]; then n=${n:0:120}; n="${n% *}..."; fi
      echo "${n:-the card stopped before it landed}" ;;
  esac
}
# The comment block() posts on the issue of a card it blocks. A headline in words (blockhead()). For a review block,
# the findings the reason names, each whole from the review file (the reason holds a finding cut at 300 characters,
# card.sh afterreview()); for any other block, the reason without temp entries. Then the review's other findings as a list (priority,
# file:line, text: no id marks, and no EARLIER, DONE-WHEN or VERDICT lines), its DECLINED findings and the output's
# tail each folded in <details>, one Next line, and a footer with the card, the kept patch and its base commit. With no
# review file there are no findings. It reads block()'s reason, shown, patch, pfiles and pnote (bash's dynamic scope).
# An issue comment holds at most 65536 characters: the lists stop at a length (the rest is in the kept review).
blockcomment() { # <card> <issue> <worktree> <reason as block() was given it, its first line>
  local all hits rest dec n note fence='```' body next kb tf='' masked
  # Entries in a shared temp folder can name private files. Keep them on the Board.
  if [[ $4 == "The build machine has too little temp space."* ]]; then
    local reason="${reason%%; largest entries in the temp folder:*}"
    set -- "$1" "$2" "$3" "$reason"
  fi
  # jq: a finding (findings()) as one Markdown line; a list of such lines as list items within <room> characters.
  local def='def item: . as $f | ($f.line | sub("^(\\[[^\\]]*\\][[:space:]]*)+"; "")) as $t
      | "**\($f.level)** " + (if $f.at != "" and ($t | startswith($f.at)) then "`\($f.at)`" + $t[($f.at | length):] else $t end);
    def list($room): reduce .[] as $i ({out: [], n: 0, left: 0}; if .n + ($i | length) + 3 > $room then .left += 1 else .out += ["- " + $i] | .n += ($i | length) + 3 end)
      | .out + (if .left > 0 then ["- \(.left) more in the kept review"] else [] end) | join("\n");'
  all=$(findings "$3.review" 2>/dev/null | jq -sc --arg r "$4" "$def"' map(. as $f | {item: item, hit: ($r | contains($f.line[:300]))})') || all='[]'
  hits=$(jq -r 'map(select(.hit) | "> " + .item) | join("\n>\n")' <<<"$all")
  n=$((45000 - ${#hits} - ${#reason})); [ "$n" -gt 0 ] || n=0
  rest=$(jq -r --argjson room "$n" "$def"' map(select(.hit | not) | .item) | list($room)' <<<"$all")
  dec=$(findings <(sed -n 's/^DECLINED:[[:space:]]*//p' "$3.review" 2>/dev/null) | jq -sr "$def"' [length, (map(item) | list(10000))] | "\(.[0])\n\(.[1])"')
  n=${dec%%$'\n'*}; dec=${dec#*$'\n'}
  body="**Blocked: $(blockhead "$4")**"
  if [ -n "$hits" ]; then
    body+=$'\n\n'"The review still finds:"$'\n'"$hits"
    note=${reason#"$4"}; [ -z "$note" ] || body+=$'\n\n'"${note# }"
  else body+=$'\n\n'"$reason"; fi
  [ -z "$rest" ] || body+=$'\n\n'"**Other findings of the last review**"$'\n'"$rest"
  [ "${n:-0}" = 0 ] || body+=$'\n\n'"<details><summary>Declined by the judge ($n)</summary>"$'\n\n'"$dec"$'\n\n'"</details>"
  while [[ $shown == *"$fence"* ]]; do fence+='`'; done
  [ -z "$shown" ] || body+=$'\n\n'"<details><summary>Last output</summary>"$'\n\n'"$fence"$'\n'"$shown"$'\n'"$fence"$'\n\n'"</details>"
  # A card that waits for the owner (ownerwait(), lib/donewhen.sh) holds its issue. The Board's Queue alone leaves it
  # blocked, and the picker skips an issue with a blocked card (snapshot/upnext/); the owner's Retry gives the card back
  # and releases the issue (retry.sh). A card a Foreman gave back already is in Held, where its release is enough.
  if [[ $4 == *": $ASKSOWNER"* || $4 == *": $NEEDSOWNER"* ]]; then
    next="Answer in this issue, then click Retry on its card in Needs you on the Board: that gives the card back and releases the issue, which is held until then. When the card is no longer in Needs you, release the issue in Held."
  elif [ -n "$patch" ]; then
    kb=$((($(wc -c < "$patch") + 1023) / 1024))
    next="\`conveyor.sh retry $2\` builds the next card from the kept work ($((pfiles)) file$([ "$((pfiles))" = 1 ] || echo s), $kb KB${pnote:+; $pnote})"
    # A card that kept the body its review read (the yes, a landing conflict): a change to the issue's visible section voids the patch
    # (resumeplan()), but a landing conflict's patch only when it must be ported: one that applies to main again gets one session and a review.
    # The Next line stays the approved one sentence: this condition is a clause of it, not a sentence after it.
    [ ! -s "$3.body" ] || next+=", or from nothing if the issue's section of what customers or staff will see changes first$([[ $4 != "rebase onto main conflicts: "* ]] || echo " and the patch no longer applies to main")"
    next+="."
  else next="\`conveyor.sh retry $2\` starts the next card on this issue."; fi
  body+=$'\n\n'"**Next:** $next"$'\n\n'"<sub>Card $1"
  [ -z "$patch" ] || body+=" · \`$patch\` · built on $(head -c 7 "${patch%.patch}.base")"
  body+='</sub>'
  # Each term of the host's terms file made [private] (termmask(), lib/records.sh), as a kept reply is: the reason and
  # the last reply shown here are a session's own words. Bug: a reply that named a term was shown as it was, and
  # gh_write refused the comment. Shown as built when there is no terms file or the mask cannot be made. The cards
  # and state folders are first named <cards> and <state>, as gh_write posts them. Bug: a folder whose path named a
  # term (the kept patch's path) was masked first, so gh_write no longer found it, and the check refused its home path.
  [ ! -e "$HOST" ] || tf=$(termsfile)
  if [ -n "$tf" ]; then
    ghnamed masked "$body"
    ! masked=$(jq -n --arg b "$masked" '{b: $b}' | termmask "$tf" b 2>/dev/null | jq -je .b) || body=$masked
  fi
  printf '%s' "$body"
}
# block() (below): the landing's reviewed patch beside the worktree (<worktree>.patch and .base) copied to <kept
# folder> with no git in the worktree, where `retry` takes the kept work from (prior(), lib/issues.sh) and `retry
# --fresh` moves it. Sets block()'s kept, patch, pfiles and pnote (<note>; bash's dynamic scope). Fails when the copy
# fails, with no part of it left.
keeplanding() { # <card> <worktree> <kept folder> <note>
  if mkdir -p "$3" 2>/dev/null && cp "$2.patch" "$3/$1.patch" 2>/dev/null && cp "$2.base" "$3/$1.base" 2>/dev/null; then
    kept=$3; patch=$3/$1.patch; pfiles=$(git apply --numstat "$patch" 2>/dev/null | wc -l); pnote=$4
  else rm -f "$3/$1.patch" "$3/$1.base" 2>/dev/null; return 1; fi
}
# The kept patch of <card> in <kept folder> on disk: the patch, its base, and the folder's own entry in kept/ (state.py
# sync of a folder), which block()'s mkdir may have just made. Bug: only the files and the folder they are in were
# synced, so a power cut after the worktree went could leave the blocked line naming a folder that is not there.
keptsync() { stdb sync "$1/$2.patch" && stdb sync "$1/$2.base" && stdb sync "$1"; } # <kept folder> <card>
# The closing line for a card that does not land. Its worktree goes, once its change is kept as a patch (a
# patch that cannot be written leaves the worktree where it is, and the reason says so); its session output, error
# output, last review, last test output, the findings of its withdrawn follow-ups, the issue body its last review read, its commit trailers, its fix rounds (donewhen.sh repeats()) and the list of what its tests passed (tests(): a retried card keeps those passes) are moved to a folder beside the cards folder, and the line names that folder. Evidence is never deleted
# here: when the folder cannot be made or a file cannot be moved, what did not move stays where it is beside the
# worktree, the line names no folder, and its reason says where the evidence is; but a line whose patch was kept
# always names the folder, whatever did not move, so the issue's next card still starts from that patch. A card that
# stopped before any session has no evidence and names no folder.
# A card that ends blocked after a review posts that review's findings as a comment on its issue first; when the
# comment cannot be posted the reason says so (the findings are still in the kept review and the review line).
# With a fifth argument the reason is posted even when the review has no findings (a GO that needs the owner's yes), and
# so it is whenever a patch is kept (a build that failed before any review): the comment names the patch.
# A card of issue 0 (a branch that names no issue) has no issue to post on: its findings are in the review line.
# A reason's first line is the sentence (what failed, what landed): the line's reason. What follows it is the end of
# the output that failed (tests, a check, a session's errors): the line's tail, its newlines kept (line() keeps the
# last 60 lines of it), so the Board shows the sentence and the output apart. SPEEDCHECKED, when set, is the version
# of the speed check that blocks the card (SPEEDCHECK, lib/testrun.sh): the line's speedcheck. BLOCKCLASS, when set,
# is the line's class, the block class the metrics give it ("proof check": a check that proves the change refused it,
# card.sh and cardland.sh, its reason starting as a failed session's does; api error, stall or timeout: a failed build
# session, failclass() above). BLOCKFILING, when set, gives the line filing: the card landed, and its filing after the
# landing failed (landfile(), lib/cardland.sh), so a pushed line after it does not hide it on the Board (jq/rows.jq).
# A failed session that was resumed (session1()) gives the line resumed. A card whose session named the store of its
# hidden test files after its last Test step gives the line hidden, that step's record with seen true, when that record
# did not already have seen true (hiddenblocked(), lib/hidden.sh), so the mark stays when the card blocks before another Test step. Called in card(), the
# line's waitSec is the seconds the card waited on other cards, for main to change and for the machine hold or the
# repair lane (card()'s waitsec and mainsec),
# as on its landed line, for the drift watch (bench/drift.sh); outside card() it has none.
# After the lock goes, a blocked product change keeps its screenshots (keepshots()) or those of the same
# patch on a retry (keptshots()), then pairs them with Before screenshots (beforeshots()).
# BLOCKLEAVE, when set: a git command in the worktree did not end (endcard(), lib/stuck.sh; cardhung(), lib/cardgit.sh), so none is run in it here:
# its work stays in the worktree, which is left where it is, and no patch of it is made.
# A worktree left where it is (BLOCKLEAVE, or a change that could not be staged) keeps the reviewed patch beside it
# (<worktree>.patch and .base, the landing's), as a held one does: after a rebuild that left no change, that patch is
# the card's only copy of its work. Bug: they were deleted with the worktree's other files. With BLOCKLEAVE a copy of
# them is the kept patch too (bug: `retry` looked for it in the kept folder alone, and found none).
# The worktree goes only after the blocked line, still under the card's lock: bug (#2713), a stop between the two left
# an open card with no worktree, which the next loop blocked again with no change to keep.
# True when <worktree>.linted is the pass that lintpassed() (lib/lint.sh) last wrote in this engine process
# (LINTEDAS): a session can write the file, not the engine's memory. block() keeps the file only then, as a retry that
# lands on the owner's yes lets its review gate take that pass (resumeplan(), lib/card.sh): a pass a session wrote
# after the last lint run, or with Lint check off, is not kept. Nor is a symbolic link, which lintpassed() never writes:
# read here through its target beside the worktree, once moved its relative target is read in the kept folder, where a
# session can put a forged pass (bug: the link was kept, and the retry's review gate took the forged pass).
lintedown() { [ -n "${LINTEDAS:-}" ] && [ -f "$1.linted" ] && [ ! -L "$1.linted" ] && [ "$LINTEDAS" = "$1"$'\t'"$(cat "$1.linted" 2>/dev/null)" ]; } # <worktree>
# What the failed session spent, for block()'s line: <worktree>.spent's object, null with no file. A file that holds no
# single JSON object (a write cut short by a power cut) is a spend not known (unread), so its cost is unpriced and
# `retry --usd` refuses a raise (usdcheck(), commands/retry.sh). Its step is the one the cut text starts with (each
# writer puts step first), else build. Bug: it was dropped as null, and the raise counted that session as free.
# block() takes the file away only once its blocked line is written: till then it is the only record of that spend.
# Bug: it went first, so a loop that stopped in between lost it (the next revive() blocks the card again), and
# `retry --usd` counted the session as free.
blockspent() { # <worktree>
  [ -e "$1.spent" ] || { echo null; return; }
  jq -ces 'if length == 1 and (.[0] | type) == "object" then .[0] else error end' "$1.spent" 2>/dev/null \
    || jq -cn --arg f "${1##*/}.spent" --arg s "$(sed -nE '1s/^\{"step":"(build|fix|rebase|review)".*/\1/p' "$1.spent" 2>/dev/null)" \
      '{step: (if $s == "" then "build" else $s end), unread: "what the session spent is not known: its \($f) held no JSON object (a write cut short?)"}'
}
block() { # <card> <issue> <worktree> <reason> [post the reason on the issue whatever the review holds]
  local k=$ST/kept/$1 f kept='' left='' stay='' hold='' patch='' pfiles='' pnote='' reason=${4%%$'\n'*} tail='' shown body d=0 size=null sp named=null err ws=null bl hb
  # One block of a card at a time: `retry` or `shut` (endcard(), lib/stuck.sh) and the loop (turnended(), revive()) can
  # end the same card at once. Each holds the card's lock (<cards>/<card>.block) through record(), and leaves a card that has
  # a blocked or closed line by then (exit 2): a second block would stage the worktree the first one removes, and
  # remove the patch the first one kept. A card that landed is still blocked when its findings at the follow-up depth cap cannot be
  # written (cardland.sh). The lock file goes once the blocked line is written, so a block that waited on it finds
  # that line. Its lines are read from the retried records too, in the same reading: `retry` takes no card lock, so it
  # can move the card's blocked line out (moveout(), lib/issues.sh) before a block that waited on the lock reads it.
  { exec {bl}>>"$CARDS/$1.block" && flock "$bl"; } 2>/dev/null || { [ -z "${bl:-}" ] || exec {bl}>&-; bl=''; }
  if stdb ask card "$1" -- issue retried "$2" 2>/dev/null | jq -es --arg c "$1" 'any(.[]; .card == $c and (.step | IN("blocked", "closed")))' >/dev/null 2>&1; then
    [ -z "$bl" ] || { rm -f "$CARDS/$1.block"; exec {bl}>&-; }
    return 2
  fi
  [ -z "${waitsec+x}" ] || ws=$((waitsec + ${mainsec:-0}))
  # Blocked by the loop, outside card() (its process gone or stuck): the blocked line carries the card's pick too.
  local PICK=${PICK:-} PICKCARD=${PICKCARD:-}; [ "$PICKCARD" = "$1" ] || heldpick "$1"
  [[ $4 != *$'\n'* ]] || tail=$(tail -n 60 <<<"${4#*$'\n'}")
  # Its claim on its files goes first: a card waiting on them goes on now, not after the comment and the evidence.
  rm -f "$3.claim" "$3.claim.new" "$3.cpatch" "$3.cpatch.new"
  # The card's work. Not after a worktree that could not be made: a branch that did not merge leaves
  # conflict marks, and the branch itself still holds that work. A worktree whose dependencies could not be linked
  # was made: a branch card's change is merged and staged in it by then, and is kept like any other. The worktree
  # goes only when its change is known to be in the patch, or known to be nothing: a change that cannot be staged
  # (an index lock) or read stays with it. A decision the card asked (ASKFILE, lib/decision.sh) is no work of it.
  [ -z "${BLOCKLEAVE:-}" ] || stay=1; if [ -z "$stay" ] && [[ $reason != worktree:* || $reason == "$NODEPS"* ]] && [ -d "$3" ]; then
    rm -f "$3/$ASKFILE"; git -C "$3" add -A 2>/dev/null && { git -C "$3" diff --cached --quiet 2>/dev/null; d=$?; } || d=2
    [ $d = 2 ] || size=$(diffsize "$3")
    # The files it changed, the first 200 ("Needs you" lists them on demand; a line stays small, so the
    # snapshot reads the whole list from the kept patch while there is one).
    [ $d != 1 ] || named=$(git -C "$3" diff --cached --name-only --no-renames 2>/dev/null | head -n 200 | jq -Rcs 'split("\n") | map(select(. != "") | .[0:300])' 2>/dev/null) || named=null
    if [ $d = 1 ] && mkdir -p "$k" 2>/dev/null && git -C "$3" diff --cached --binary --no-renames > "$k/$1.patch" 2>/dev/null && git -C "$3" rev-parse HEAD > "$k/$1.base" 2>/dev/null && keptsync "$k" "$1"; then
      kept=$k; patch=$k/$1.patch; pfiles=$(git -C "$3" diff --cached --name-only --no-renames | wc -l)
    elif [ $d != 0 ]; then
      rm -f "$k/$1.patch" "$k/$1.base" 2>/dev/null; stay=1
      reason="${reason:0:1100} [the card's change could not be kept as a patch in $k: its worktree is left at $3]"
    elif [ -s "$3.patch" ] && [ -s "$3.base" ]; then
      # The one rebuild left the worktree with no change (its session did nothing, or took everything back): the
      # reviewed change it was rebuilding is still the card's work, in the patch file the landing made.
      keeplanding "$1" "$3" "$k" 'the reviewed change from before the rebuild, which left no change of its own' && keptsync "$k" "$1" || {
        # keeplanding() set them: a line or comment that named the removed copy would send `retry` to no patch.
        rm -f "$k/$1.patch" "$k/$1.base" 2>/dev/null; kept='' patch='' pfiles='' pnote='' hold=1; reason="${reason:0:1100} [the reviewed change from before the rebuild could not be kept as a patch in $k: it is left at $3.patch]"; }
    fi
  elif [ -n "${BLOCKLEAVE:-}" ] && [ -s "$3.patch" ] && [ -s "$3.base" ]; then
    # A copy that fails keeps nothing: the worktree, and the patch beside it, stay where they are.
    keeplanding "$1" "$3" "$k" 'the reviewed change its landing kept; any later work is left in the worktree' || :
  fi
  f=$(grep -Ev "$UNRECORDED" "$3.review" 2>/dev/null)
  # The comment is one argument, and an issue comment at most 65536 characters: it shows the output's last whole lines
  # within 4000 characters (the blocked line keeps all 60), and the findings within the room blockcomment() gives them.
  # A reason with no output of its own (a review block's is one line) shows the card's last session reply
  # (lastreply(), lib/followups.sh), read before the evidence moves; not when the reason already quotes that reply
  # (nochange(), lib/followups.sh: "Its last reply: ..."), so the comment does not show it twice.
  shown=$tail; [ -n "$shown" ] || { sp=$(lastreply "$3.out"); [ -z "$sp" ] || [[ $reason == *"${sp:0:200}"* ]] || shown=$(lastreply "$3.out" whole | tail -n 60); }
  [ ${#shown} -le 4000 ] || { shown=${shown: -4000}; [[ $shown != *$'\n'* ]] || shown=${shown#*$'\n'}; }
  body=$(blockcomment "$1" "$2" "$3" "${4%%$'\n'*}")
  [ -z "$f${5:-}$patch" ] || [ "$2" = 0 ] || err=$(gh_write issue comment "$2" --body "$body" 2>&1 >/dev/null) || if [ $? = 3 ]; then
    reason="${reason:0:1100} [$([ -n "$f" ] && echo "the review's findings" || echo this) not posted on the issue: ${err:0:600}]"
  else reason="${reason:0:1100} [$([ -n "$f" ] && echo "the review's findings" || echo this) could not be posted on the issue]"; fi
  # Its entry in the attempts record of its issue, read before its session output and test output move (blockattempt(), lib/attempts.sh).
  blockattempt "$(attemptkey "$2" "$1")" "$1" "$3" "$reason" || :
  # covered: the COVERED-BY lines of its replies (speedproof.sh hollowproof()), which a retry that lands its kept patch is checked on;
  # outside: the findings its judge found outside its change (judged()), which the retry files when it lands;
  # effects: the kind (harm or self-heals) its judge gave each finding it accepted (judged()), which the retry's filing reads;
  # stabilised: the STABILISED lines of its replies (speedproof.sh stabilised()), which a retry's check reads when its fix's reply names none; bugproved: its proved test files (bugcase.sh bugkeep()), which a retry proves again before its review when its session changes one (bugreproof());
  # assumed: the `Assumed: ` lines of its replies (assumedkeep(), lib/donewhen.sh), which the retry's review is shown with the kept patch (reviewseen(), lib/card.sh); one not moved stays beside the worktree, as the reason says.
  # out.first, out.first-2 and so on: the output of each earlier try with no price to read (outfirst(), lib/records.sh), and outerr.first and on, a Codex
  # try's stderr, which the last try's output (out) wrote over: a build that stalled twice is blocked with no line for outkeep() to keep them by.
  # events.first and err.first, then -2 and on: a failed review's first attempt's, which its kept folder could not hold then (reviewleft()). The conversation id of an agy build shut before session1() kept it is kept first (agyidkeep()): once its .out is moved, tidy() (agypurge(), lib/claudelast.sh) cannot read it.
  # keptat: the commit of the run that passed each pass of rerun (testlist.sh keptadd()), which the retry's reuse of its pass names; linted: its lint pass (lintpassed(), lib/lint.sh), which a retry that lands from the kept patch keeps while lintstands() holds, kept only when this process wrote it (lintedown(): one a session wrote is removed); dwerr: dwwhy(); mockup.html: the copy of the issue's mockup its build and review read (cardmockup(), lib/mockup.sh): a retry that would land with no review is reviewed again when the mockup stored then is another (resumeplan(), lib/card.sh); one not moved is removed below, and the retry is reviewed again.
  [ ! -e "$3.github" ] || cc_block_cleanup "$3" "$reason" # the run of its GitHub check and its branch end (lib/cardchecks.sh)
  lintedown "$3" || rm -f "$3.linted"; agyidkeep "$3" "$3.out"; for f in "$3".{out,err,dwerr,review,test,testlog,withdrawn,approvals,body,trailers,rounds,rerun,keptat,linted,bugproved,covered,outside,effects,stabilised,assumed,docskept,docsadvice,github,mockup.html,out.first,outerr.first,events.first,err.first} "$3".out.first-* "$3".outerr.first-* "$3".events.first-* "$3".err.first-*; do
    [ -e "$f" ] || continue
    if mkdir -p "$k" 2>/dev/null && mv -f "$f" "$k/" 2>/dev/null; then kept=$k; else left=1; fi
  done
  if [ -e "$3.notes.json" ]; then
    if mkdir -p "$k/feedback" 2>/dev/null && mv -f "$3.notes.json" "$k/feedback/$1.notes.json" 2>/dev/null; then kept=$k; else left=1; fi
  fi
  if [ -d "$3.feedback" ] && [ ! -L "$3.feedback" ]; then
    if mkdir -p "$k/feedback" 2>/dev/null; then
      local fb fbok=1 fbmoved=''
      for fb in "$3.feedback"/*; do
        [ -e "$fb" ] || [ -L "$fb" ] || continue
        if mv -f "$fb" "$k/feedback/" 2>/dev/null; then fbmoved=1; else fbok=0; left=1; fi
      done
      [ "$fbok" = 1 ] && rmdir "$3.feedback" 2>/dev/null || left=1
      [ -z "$fbmoved" ] || kept=$k
    else left=1; fi
  fi
  [ -z "$left" ] || { [ -n "$patch" ] || kept=''; reason="${reason:0:1200} [evidence not moved to $k: it is still at $3.out, .out.first, .out.first-2 and on, .outerr.first and on, .err, .dwerr, .events.first, .err.first and on, .review, .test, .testlog, .withdrawn, .body, .trailers, .rounds, .rerun, .keptat, .bugproved, .covered, .outside, .effects, .stabilised, .assumed, .docskept, .docsadvice]"; }
  # The session or review that failed: what it spent is on this line (spent, and its tokens), so it is priced; its .out.unpriced goes here, once for each branch below.
  sp=$(blockspent "$3") || sp=null; rm -f "$3.out.unpriced"; hb=null; ! declare -F hiddenblocked >/dev/null || hb=$(hiddenblocked "$1" "$3") # hb: the hidden record with seen true, when a session named the store after the card's last Test step and the last hidden record did not already have seen true (lib/hidden.sh)
  local j1; j1=$(jq -c '.firstTry.spent | objects | select(.judge | type == "object")' <<<"$sp" 2>/dev/null) || j1=''; [ -z "$j1" ] || reviewjudge "$1" "$2" "$j1" soft
  reading fresh >/dev/null 2>&1
  # The tail comes on stdin: it can be more than one argument can hold. The line is on disk (RECSYNC: a failed sync ends this process in record(), the worktree kept) before the worktree goes, as the kept patch and base are (stdb sync, above): bug, a power cut kept the removal and lost the line or the kept work.
  RECSYNC=1 record "$1" "$2" blocked blocked "$(printf '%s' "$tail" | jq -cRs --arg r "$reason" --arg k "${kept:+kept/$1}" --argjson d "$size" --argjson e "$(ending)" --argjson sp "$sp" --argjson p "${named:-null}" --arg sc "${SPEEDCHECKED:-}" --argjson ws "$ws" --arg bc "${BLOCKCLASS:-}" --arg bf "${BLOCKFILING:-}" --argjson hb "$hb" '. as $t | {reason:$r,kept:$k} + (if $t == "" then {} else {tail: $t} end)
    + (if $sc == "" then {} else {speedcheck: ($sc | tonumber)} end) + (if $bc == "" then {} else {class: $bc} end) + (if $bf == "" then {} else {filing: true} end) + (if $ws == null then {} else {waitSec: $ws} end) + (if $d == null then {} else {diff: $d} end) + (if $p == null then {} else {paths: $p} end) + (if $hb == null then {} else {hidden: $hb} end) + $e
    + (if $sp == null then {} else {spent: $sp, tokens: {claude: ($sp.tokens.claude // 0), codex: ($sp.tokens.codex // 0)}} end)
    + (if ($sp.stalls // 0) > 0 then {stalls: $sp.stalls} else {} end) + (if ($sp.resumed // 0) > 0 then {resumed: $sp.resumed} else {} end)')" && rm -f "$3.spent"
  [ -z "$bl" ] || { rm -f "$CARDS/$1.block"; exec {bl}>&-; }
  # Capture can take minutes. Release the lock first, but keep the worktree until After images are safe.
  local SHOTDIR SHOTCMD
  if [ "$d" = 1 ] && [ -n "$patch" ] && shotsetting mockup && git -C "$3" diff --cached --no-renames --name-only | productpaths; then
    keepshots "$3" "$k" "$1"
    # A retry without new images can reuse the previous card's screenshots while its patch still matches.
    [ -e "$k/shots" ] || [ -z "${from:-}" ] || [ -z "${fromk:-}" ] || keptshots "$fromk" "$from" "$k" "$1"
    [ ! -e "$k/shots/shots.json" ] || beforeshots "$3" "$k" "$1"
  fi
  [ -z "$stay$hold" ] || { cxlastpurge "$3"; mutclear "$3"; }; if [ -n "$hold" ]; then git worktree remove --force "$3" 2>/dev/null; rm -rf "$3".briefs "$3".deps "$3".excerpts "$3".ochome; rm -f "$3".acct "$3".acct.lock "$3".events "$3".firsttry "$3".firsttry.new "$3".reviewed "$3".index "$3".msg "$3".review.new "$3".trust "$3".carried "$3".live "$3".live.tmp "$3".live.act "$3".live.act.tmp "$3".live.act.r "$3".live.judge "$3".idle "$3".nocap "$3".capheld "$3".claim "$3".claim.new "$3".cpatch "$3".cpatch.new "$3".stack "$3".settings "$3".opencode.json "$3".donewhen "$3".assumed.new "$3".unfixed "$3".stalled "$3".claudelast "$3".claudelast.new "$3".mockup.html "$3".mockup.frames.txt "$3".before "$3".fastfit "$3".gitconfig "$3".turnwait # cxlastpurge: the Codex session file the record names, before the record goes (tidy() does it for its own)
  elif [ -z "$stay" ]; then tidy "$3" ${left:+keep}; else rm -f "$3".acct "$3".acct.lock "$3".events "$3".firsttry "$3".firsttry.new "$3".reviewed "$3".index "$3".msg "$3".review.new "$3".trust "$3".carried "$3".live "$3".live.tmp "$3".live.act "$3".live.act.tmp "$3".live.act.r "$3".live.judge "$3".idle "$3".nocap "$3".capheld "$3".claim "$3".claim.new "$3".cpatch "$3".cpatch.new "$3".stack "$3".settings "$3".opencode.json "$3".donewhen "$3".assumed.new "$3".unfixed "$3".stalled "$3".claudelast "$3".claudelast.new "$3".mockup.html "$3".mockup.frames.txt "$3".before "$3".fastfit "$3".gitconfig "$3".turnwait; rm -rf "$3".ochome; fi
  # Its reason counted toward a repeat issue (repeatfile(), lib/repeats.sh), in the background: the block does not wait
  # on GitHub. Not with the records' lock (9) or the loop's run lock (8), which it would hold after this process ends.
  repeatfile "$1" "$2" "$reason" </dev/null >/dev/null 8>&- 9>&- &
  return 0
}
