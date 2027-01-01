# SPDX-License-Identifier: Apache-2.0
# Push anyway (`conveyor.sh push-anyway`, commands/full-test.sh): what landed is pushed now, with no test file run. push()
# makes the push, with PUSHBY anyway. lib/push.sh sources this file.
# It works while a push runs its tests or looks for the landing that broke one, and after a push that failed. A push that
# runs is ended first by push-stop, with its rules for the Foreman. The loop and its cards go on.
# Two quick checks run on the commit it pushes (pushquick()), before the running push is stopped, and again in
# pushtested() on a commit they did not check: main moved, or is a merge with the remote's commits. They cannot be
# skipped, and a failed one pushes nothing. Git runs no pre-push hook, as a hook can run the tests (pushone()).
# It works only with one address for fetch and push (quickaddr()), so the privacy scan reads what the repository that
# gets the commits lacks.
# One at a time: $PUSHED.anyway is locked from the press to the end of the push. Each other push writes its record
# ($PUSHING) and then looks at that lock (pushtested()), and this command takes the lock and then reads the record. So
# no push started meanwhile runs its tests: it is stopped here, or gives way there.
# With --at, the newest landed commit that the Board or Pulse named to the owner, no card that landed after it is pushed:
# main's commit at the press is refused when it holds one (anywayconfirmed()), and is else the one pushed.
# The files that failed and those that did not run are on record in $PUSHED.skipped (pushskipsave()), a JSON line a push:
# {sha, time, by, why (or null), failed, notRun, passed ({<file>: the commit that a push or a suite passed it on since}),
# released (those a release's suite passed since)}. They are of Conveyor's own push tests and of the full suite of Push
# landed: a test that only a pre-push hook runs is not among them. A push leaves them out, also of its pre-push hook
# (pushskips(), pushhookheld()), until a commit changes them: then they run before each push, also with the push check
# off, until they pass, and again when a later commit changes them (pushskipdue()). The suite of Push landed leaves them out
# as a push does (FULLHELD, fullrun()). Any other run of the whole suite has them among its files (suitereuse(),
# lib/fulltest.sh) and takes no kept pass for them (fullcached(), lib/fullcache.sh). A pass is noted
# by pushskippass(); only a release's own run clears a file for a release, and for good.
declare -F relprivacy > /dev/null || . "${BASH_SOURCE[0]%/*}/relprivacy.sh" || return 1 # for quickprivacy()
ANYWAY_LOG=${STATE%/*}/pushanyway.log
# The running push's record as push-stop ended it, for pushskipfailed(); the results of the suite of Push landed that was ended
# (anywaysuite()); 1 once a push of such a suite was seen; and the commit that the two quick checks passed on.
ANYWAYLIVE=null
ANYWAYSUITE=null
ANYWAYFULL=''
ANYWAYCHECKED=''
ANYWAYADDR='' # the one address that the privacy scan was made for (quickaddr())
ANYWAYAT=''
pushanyway() { # [--at <commit>] [--by <who>] [--why <text>]
  local lk hk='' sha o c n rc by='' said='' who=owner why='' fm='' quickwhy=''
  while [ $# != 0 ]; do
    [[ $1 == --at && ${2:-} =~ ^[0-9a-f]{40,64}$ ]] || { [[ $1 == --by || $1 == --why ]] && [[ ${2:-} == *[![:space:]]* && $2 != *$'\n'* ]]; } \
      || { echo "usage: conveyor.sh push-anyway [--at <commit>] [--by <who>] [--why <text>]" >&2; return 2; }
    case $1 in --at) ANYWAYAT=$2 ;; --by) by=$2 ;; *) said=$2 ;; esac
    shift 2
  done
  taheld '{}' # sets fm in a Foreman session, and a why that is not this command's
  if [ -n "$fm" ]; then
    who=Foreman by=Foreman
    [ -n "$said" ] || { echo "conveyor: push-anyway: the Foreman must give --why <reason>; nothing pushed" >&2; return 2; }
  fi
  { exec {lk}>>"$PUSHED.anyway"; } 2>/dev/null || { echo "conveyor: push-anyway: the lock $PUSHED.anyway could not be made; nothing pushed" >&2; return 1; }
  # The short wait is for a push that only looks at the lock (pushanywayruns()).
  flock -w 1 "$lk" || { echo "conveyor: a Push anyway is under way already; this one pushes nothing" >&2; return 2; }
  sha=$(mainsha) || { echo "conveyor: push-anyway: main could not be read; nothing pushed" >&2; return 1; }
  # An old copy of origin's default branch can hold a landing that origin lacks now, so nothing is judged from it.
  why=$(prfetch) || { PUSHBY=anyway nowrefused "what waits for a push is not known: $why"; return 1; }
  o=$(fullowed "$sha") || { PUSHBY=anyway nowrefused "no landed commit of main (${sha:0:12}) waits for a push"; return 2; }
  relshare || { rc=$?; [ $rc != 2 ] || PUSHBY=anyway nowrefused "$RELNOPUSH" quiet; return $rc; }
  anywaymay || { rc=$?; echo "conveyor: push-anyway: $quickwhy; nothing pushed" >&2; return $rc; }
  anywayconfirmed "$sha" && pushquick "$sha" || { PUSHBY=anyway nowrefused "$quickwhy"; return 1; }
  why="Push anyway by $([ -n "$fm" ] && echo "the Foreman: $said" || echo "${by:-the owner}")"
  rc=0; anywaystop "$why" || rc=$?
  [ $rc = 0 ] || [ $rc = 3 ] || return $rc
  # Asked again once no push runs: one that ran during the quick checks can have failed in its hook since. No push that
  # starts later gets that far, as it gives way to this one.
  [ $rc = 3 ] || anywaymay || { rc=$?; PUSHBY=anyway nowrefused "$quickwhy"; return $rc; }
  read -r c n <<<"$o"
  set -m; ( set +m; trap '' HUP; exec {LOGFD}>&- && exec {LOGFD}>&2
    if [ $rc = 3 ]; then
      anywaywait "$why" || { PUSHBY=anyway nowrefused "the push that runs could not be stopped ($ANYWAY_LOG)" quiet; exit 1; }
      anywaymay || { PUSHBY=anyway nowrefused "$quickwhy"; exit 1; }
    fi
    unset CONVEYOR_FOREMAN # the mark of this command alone (ask(), foreman/lib.sh)
    # Set, not given on push's line: see push-now (pushnow(), lib/fulltest.sh).
    RELKEPT=$hk; PUSHBY=anyway; ANYWAYWHO=$who; ANYWAYBY=${by:-owner}; ANYWAYWHY=$said; push "$c" "$n" ${ANYWAYAT:+"$sha"} {lk}>&- ) > "$ANYWAY_LOG" 2>&1 < /dev/null 8>&- &
  set +m; exec {hk}>&- {lk}>&-
  echo "conveyor: main (${sha:0:12}) is being pushed, its tests skipped by the $who${said:+: $said}"
}
# Whether a Push anyway runs, for another push: one that cannot tell goes on.
pushanywayruns() {
  local fd rc=1
  { exec {fd}>>"$PUSHED.anyway"; } 2>/dev/null || { echo "conveyor: the lock $PUSHED.anyway could not be read" >&2; return 1; }
  flock -n -s "$fd" || rc=0
  exec {fd}>&-; return $rc
}
# Whether who asked may skip the tests now: the owner always, the Foreman (the caller's fm) by anywaycause(). Else the
# reason is in the caller's quickwhy, with exit 2, or 1 when that could not be read.
anywaymay() {
  local own
  [ -n "$fm" ] || return 0
  own=$(anywaycause) || { quickwhy='the results of the last pushes could not be read'; return 1; }
  [ "$own" = true ] || { quickwhy="the last push did not fail on a test file in Conveyor's own push tests, so the Foreman may not skip the tests: use push-now, or ask the owner to press Push anyway"; return 2; }
}
# Whether all that a push of <commit> sends was there when the owner confirmed it (ANYWAYAT; none: nothing to hold to).
# Else the reason is in the caller's quickwhy.
anywayconfirmed() { # <commit>
  local new
  [ -n "$ANYWAYAT" ] || return 0
  git merge-base --is-ancestor "$ANYWAYAT" "$1" 2>/dev/null || { quickwhy="main does not hold ${ANYWAYAT:0:12}, the commit that was confirmed"; return 1; }
  new=$(pushcards "$1" "$ANYWAYAT") || { quickwhy="the cards that landed since ${ANYWAYAT:0:12} could not be read"; return 1; }
  [ -z "$new" ] || { quickwhy="$(grep -c . <<<"$new") more card(s) landed since the press was confirmed: press Push anyway again to push them too"; return 1; }
}
# Ends the push that runs, if any, through push-stop, also in its pre-push hook, and keeps its record in ANYWAYLIVE; then
# the suite of Push landed, if its tests run (anywaysuite()). 3: push-stop may not end the push now, as git push can be
# sending (its exit 3). 0: none runs any more. Any other refusal (a Foreman's stop that only the owner may make) or
# failure stops this command too, with the reason.
anywaystop() { # <why>
  local r='' out pid='' start='' job='' by='' rc=0
  if [ -e "$PUSHING" ]; then
    r=$(jq -ce . "$PUSHING" 2>/dev/null) || r=''
    [ -z "$r" ] || jqget "$r" pid pid procStarted start job job by by || return 1
    [ "$by" != full ] || ! p_alive "$pid" "$start" || ANYWAYFULL=1
    out=$(CONVEYOR_MAIN=$MAIN "$BASH" "$HERE/conveyor.sh" push-stop --in-hook ${fm:+--job "$job"} --why "$1" 2>&1) || rc=$?
    if [ $rc = 0 ]; then
      ANYWAYLIVE=${r:-null}
      echo "$out"
    elif [ -e "$PUSHING" ] && [ -n "$r" ] && p_alive "$pid" "$start"; then
      [ $rc != 3 ] || return 3
      echo "$out" >&2
      echo "conveyor: push-anyway: the push that runs could not be stopped; nothing pushed" >&2
      return 2
    fi
  fi
  anywaysuite "$1"
}
# Whether Push landed's run of the full suite, or the push after it, goes on.
anywaysuiteruns() { jq -e '.how == "push"' "$FULLTEST.running" > /dev/null 2>&1 && ! flock -n "$FULLTEST.lock" true; }
# Ends Push landed's run of the full suite (fullstop(), lib/fullstop.sh) and keeps its results in ANYWAYSUITE, for
# pushskipfailed(). Only anywaystop() calls it, with no push left: a push that this suite starts later gives way to this
# command (pushtested()), so the stop never cuts one that sends. A suite whose push was seen has ended its tests, and is
# left to write its line. The Foreman needs the same yes as for the stop of a push.
anywaysuite() { # <why>
  local wt=$CARDS/fulltest/wt m sha counts out pack='' act id
  [ -z "$ANYWAYFULL" ] && anywaysuiteruns || return 0
  m=$(jq -ce . "$FULLTEST.running") && jqget "$m" sha sha && counts=$(jq -c 'if .counts then {failed: .counts.files.failed, unrun} else null end' <<<"$m") \
    || { echo "conveyor: push-anyway: the record of the full test run could not be read; nothing pushed" >&2; return 1; }
  if [ -n "$fm" ]; then
    act="Stop the full test suite of Push landed on ${sha:0:12}: $1"
    stopallowed "$act" || return 2
    id=$(standinglog push-stop "$act") || { echo "conveyor: push-stop: the reason is not in the ruling log; nothing stopped" >&2; return 1; }
    exec {pack}>&-
  fi
  out=$(fullstop "stopped: $1" 2>&1) || ! anywaysuiteruns \
    || { echo "$out" >&2; echo "conveyor: push-anyway: the full test run of Push landed could not be stopped; nothing pushed" >&2; return 2; }
  echo "$out${id:+; logged as $id}"
  ANYWAYSUITE=$(suitegot "$wt" "$sha" "$counts") && [ -n "$ANYWAYSUITE" ] \
    || { ANYWAYSUITE=null; echo "conveyor: push-anyway: the results of the full test run could not be read; nothing pushed" >&2; return 1; }
}
# What the full suite run in <worktree> on <commit> got to, for pushskipfailed(), from the files it left there. <ended>:
# once it runs its failed cases again alone, its marker's {failed, unrun (fullunrun(), lib/fulllimit.sh)}, as its logs
# are then of those reruns. of: the files it runs when it takes the other passes from an earlier run (suitereuse()).
suitegot() { # <worktree> <commit> <ended, or null>
  suiteresults "$1" | jq -c --arg sha "$2" --argjson ended "$3" --slurpfile of <(jq -R 'select(. != "")' "$1.files" 2>/dev/null) '
    if $ended != null then $ended | {$sha, ended: true, failed: (.failed | arrays), unrun: (.unrun | arrays)} else {$sha, ended: false, failed: [to_entries[] | select(.value == "fail") | .key],
      ok: [to_entries[] | select(.value == "ok") | .key], $of} end'
}
# Whether the owner lets the Foreman stop a push or its tests (the standing kind push-stop, and no word of <act> that
# always waits for the owner). The caller's pack then holds the pack's lock, for its line of the ruling log.
stopallowed() { # <act>
  local on held
  packlock pack || { echo "conveyor: push-stop: the pack could not be locked; nothing stopped" >&2; return 1; }
  standinglist on || { echo "conveyor: push-stop: the pack's standing kinds could not be read; nothing stopped" >&2; return 1; }
  jq -e 'index("push-stop") != null' <<<"$on" > /dev/null \
    || { echo "conveyor: push-stop: the standing kind push-stop is off, so only the owner can stop this push: they run conveyor.sh push-stop or turn the kind on; nothing stopped" >&2; return 2; }
  heldlist held && held=$(jq -r --arg t "$1" "$HELDIN"'. as $l | $t | heldnames($l) | join(", ")' <<<"$held") \
    || { echo "conveyor: push-stop: the pack's auto.reserved or the owner's profile could not be read; nothing stopped" >&2; return 1; }
  [ -z "$held" ] || { echo "conveyor: push-stop: this stop names what always waits for the owner ($held), so only the owner can stop this push: they run conveyor.sh push-stop; nothing stopped" >&2; return 2; }
}
# Waits for the push that anywaystop() may not end now, and ends it as soon as it may: its hook can start, or its tests
# run again, after the press. Fails as anywaystop() does. The wait is for the push's own lock, at most a second a turn.
anywaywait() { # <why>
  local rc
  while :; do
    rc=0; anywaystop "$1" || rc=$?
    [ $rc = 3 ] || return $rc
    flock -w 1 "$PUSHED.lock" true || :
  done
}
# The two quick checks on <commit>, in a worktree of it, once it is known that the push goes where git fetches from
# (quickaddr()). Fails with the reason in the caller's quickwhy.
pushquick() { # <commit> [<worktree>]
  local wt=${2:-$CARDS/pushanyway} last=''
  [ "$1" != "$ANYWAYCHECKED" ] || return 0
  quickwhy=''
  # A lock that cannot be had leaves no reason of its own.
  pushshut quickaddr "$1" || { quickwhy=${quickwhy:-"the push address could not be read: the lock $PUSHED.gate could not be taken"}; return 1; }
  if pushwt "$wt" "$1"; then quickbase "$1" && quickprivacy "$1" "$wt" "$last" && quickengine "$1" "$wt" "$last"
  else quickwhy="the worktree of ${1:0:12} for the checks of Push anyway could not be made"; fi
  pushwt "$wt"
  [ -z "$quickwhy" ] || return 1
  ANYWAYCHECKED=$1
}
# The two quick checks for an ordinary push that runs no pre-push hook (pushhookheld()): a hook of the project can hold
# its privacy check. Read anew for each push, in a worktree of its own, as a press of Push anyway meanwhile uses the other.
pushnohook() { # <commit>
  ANYWAYCHECKED=''
  pushquick "$1" "$CARDS/pushquick" \
    || { quickwhy="this push runs no pre-push hook, for the test files that Push anyway skipped, so it needs the two checks of Push anyway: $quickwhy"; return 1; }
}
# Whether git pushes to one address, the one that prfetch() fetches from. It is read in the worktree that the push is made
# from, as git's settings can differ for a worktree (includeIf), and with push.env, as the push is made. Run it under
# pushshut(): a push that runs makes and removes that worktree under the same lock (pushone()), and one that is there is
# only read. A relative path is refused: git reads it from the folder it runs in, so the fetch and the push differ. No
# address is printed: it can hold a password.
quickaddr() { # <commit>
  local wt=$CARDS/push own='' to from ok=1
  if ! { [ -e "$wt/.git" ] && git -C "$wt" rev-parse --git-dir > /dev/null 2>&1; }; then
    own=1; pushwtnew "$wt" "$1" > /dev/null 2>&1 || { quickwhy="the push address of $REMOTE could not be read: the worktree $wt could not be made"; return 1; }
  fi
  readaddr "$wt" || ok=''
  [ -z "$own" ] || git worktree remove --force "$wt" 2>/dev/null
  if [ -z "$ok" ]; then quickwhy="the push address of $REMOTE could not be read"
  elif [ "$to" != "$from" ]; then
    quickwhy="Push anyway works only with one address for fetch and push, and git pushes $REMOTE to $([[ $to == *$'\n'* ]] && echo 'more than one address' || echo 'another address than it fetches from')"
  # Accepted: an absolute path, <scheme>://, and ssh's <host>:<path>, not a remote helper's <helper>::<address>.
  elif ! [[ $to == /* || $to =~ ^[A-Za-z][A-Za-z0-9+.-]*:// || ( $to =~ ^[^/]+: && ! $to =~ ^[A-Za-z0-9]+:: ) ]]; then
    quickwhy="Push anyway works only with one address for fetch and push, and the address of $REMOTE is a relative path, which names another repository in each worktree: give $REMOTE the absolute path"
  fi
  [ -z "$quickwhy" ] && ANYWAYADDR=$to
}
# The caller's to and from: each address git pushes to from the push <worktree>, a line each, and the one it fetches from.
readaddr() { # <worktree>
  local e=()
  # shellcheck disable=SC2034 # the caller's
  pushenv e && to=$(cd "$1" && env "${e[@]}" git remote get-url --push --all "$REMOTE" 2>/dev/null) \
    && from=$(cd "$MAIN" && env "${e[@]}" git remote get-url "$REMOTE" 2>/dev/null)
}
# Whether both addresses are still the one that the privacy scan was made for, for pushone() right before a `git push`
# that runs no hook: the settings can change after the scan, which passed over what another repository holds already.
addrsame() { # <worktree>
  local to='' from=''
  readaddr "$1" && [ "$to" = "$ANYWAYADDR" ] && [ "$from" = "$ANYWAYADDR" ] && return
  echo "conveyor: the address of $REMOTE changed after the privacy scan, or could not be read again, so nothing is sent: push again to scan for the new address"
  return 1
}
# In the caller's last, what the remote holds of <commit> on main's branch, fetched now, or nothing with no commit in
# common: then all of its commits are sent.
quickbase() { # <commit>
  local tip
  tip=$(prfetch) || { quickwhy="the privacy scan of ${1:0:12} could not run: $tip"; return 1; }
  last=$(git merge-base "$1" "$tip" 2>/dev/null) || last=''
}
# The privacy scan (privacy/check.sh) of each file that the commits origin lacks add or change, and of each of those
# commits: a file that a later one removes or cleans is sent too. In a private repository as well.
quickprivacy() { # <commit> <worktree> <the last commit origin holds, or "">
  local terms base=$3
  terms=$(termsfile) || terms=''
  [ -n "$terms" ] || ! termsnamed || { quickwhy="the privacy scan of ${1:0:12} could not run: the host file's terms file cannot be read"; return 1; }
  [ -n "$base" ] || base=$(git hash-object -t tree /dev/null) \
    || { quickwhy="the privacy scan of ${1:0:12} could not run: the commits to push could not be read"; return 1; }
  # relprivacy() adds its reasons, each with its file, to this array.
  quickwhy=$(cd "$2" && why=() allow=() passed=() && relprivacy "$1" "$3" "$terms" "$base" && printf '%s' "${why[*]}") \
    || quickwhy="the privacy scan of ${1:0:12} could not run${quickwhy:+: $quickwhy}"
  [ -z "$quickwhy" ]
}
# For a commit that holds the engine: its `conveyor.sh control` starts and answers with the control record. It runs on the
# worktree as its project, with a new state folder there and no host file, so it reads and writes nothing of this one.
# A commit without the engine passes, unless one of the commits to push took the engine's conveyor.sh out.
quickengine() { # <commit> <worktree> [<the last commit origin holds>]
  local d out rc=0
  if [ ! -e "$2/conveyor/conveyor.sh" ]; then
    out=$(git rev-list -n 1 --full-history "$1" ${3:+"^$3"} -- conveyor/conveyor.sh) || { quickwhy="the engine of ${1:0:12} could not be checked: the commits to push could not be read"; return 1; }
    [ -z "$out" ] || quickwhy="the engine of ${1:0:12} does not start: ${out:0:12} removes conveyor/conveyor.sh"
    [ -z "$quickwhy" ]; return
  fi
  d=$(mktemp -d) || { quickwhy="the engine of ${1:0:12} could not be checked: no temporary folder"; return 1; }
  out=$(cd "$2" && env -u CONVEYOR_HERE_DIR -u CONVEYOR_HERE_HEAD -u CONVEYOR_STDB_SOCK CONVEYOR_RERAN=1 CONVEYOR_MAIN="$2" CONVEYOR_CARDS="$d/cards" \
    XDG_CONFIG_HOME="$d/config" XDG_DATA_HOME="$d/data" timeout --kill-after=5 60 bash conveyor/conveyor.sh control 2>"$d/err" < /dev/null 8>&-) || rc=$?
  if [ $rc != 0 ]; then quickwhy="the engine of ${1:0:12} does not start: conveyor.sh control ended with exit $rc: $(tail -n 1 "$d/err" | cut -c1-300)"
  elif ! jq -e '.mode | strings' <<<"$out" > /dev/null 2>&1; then quickwhy="the engine of ${1:0:12} does not answer: conveyor.sh control printed no control record"; fi
  rm -rf "$d"
  [ -z "$quickwhy" ]
}
# The push lines since the last push that reached origin, as one JSON array.
pushsince() {
  stdb ask lines cards | jq -cs 'map(select(.step == "push" or .step == "pushed")) | .[(map(.step == "pushed") | rindex(true) // -1) + 1:]'
}
# Of a push line: the test files that Conveyor's own push tests failed on. A failed batch check ("batch <name>") is none,
# and a pre-push hook that failed or ran out of time gives no failedChecks.
PUSHOWNFAILED='def ownfailed: [.failedChecks // [] | .[] | select(startswith("batch ") | not)];'
# Starts PUSHSKIP with the test files that failed: in the last push that failed since the last one that reached origin
# (but for Push anyway's own, which runs no test), in the push that was stopped (ANYWAYLIVE), and in the suite of Push
# landed that was stopped (ANYWAYSUITE), or else in the last full test run (pushsuitered()). Each is a test file of the commit it failed
# on: a landing since can have removed it. pushtests() can also return before pushskips() with no file of its own to run.
# Its notRun gets the files that the stopped push had chosen and not run, those that a suite that ended could not start
# (unrun), and those that this suite, when it did not end, had not passed on <commit>, or on its own commit, whose files a landing since can have removed too. Its ok gets those
# that the suite had passed on <commit>.
pushskipfailed() { # <commit>
  local red='' failed suite=$ANYWAYSUITE s all='' ran=''
  failed=$(pushsince | jq -r "$PUSHOWNFAILED"'map(select(.result == "fail" and .stage != "anyway")) | last // {} | ownfailed[]')$'\n' || return 1
  red=$(pushsuitered "$1") || return 1
  if [ -n "$red" ] && [ "$suite" = null ]; then
    # A failed run's logs are gone, and its line names the files that did not run. A line of an older engine has no unrun.
    if jq -e '.state == "failed"' <<<"$red" > /dev/null; then
      suite=$(jq -c '{sha, ended: true, failed: [], unrun: (if has("unrun") then .unrun | arrays else [] end)}' <<<"$red")
    else suite=$(suitegot "$CARDS/fulltest/wt" "$(jq -r .sha <<<"$red")" null); fi
    [ -n "$suite" ] || return 1
  fi
  if [ -n "$red" ]; then
    s=$(testtracked "$MAIN" "$(jq -r .sha <<<"$red")") || return 1
    # A case is "<file>: <case>", or the file alone (testfails(), lib/testrun.sh).
    failed+=$(jq -r --arg fs "$s" '[.cases[].case | strings] as $c | $fs | split("\n")[] | select(. != "")
      | select(. as $f | any($c[]; . == $f or startswith($f + ": ")))' <<<"$red") || return 1
  fi
  if [ "$suite" != null ]; then
    s=$(jq -r .sha <<<"$suite") && all=$(testtracked "$MAIN" "$1") && ran=$(testtracked "$MAIN" "$s") || return 1
  fi
  PUSHSKIP=$(jq -cn --arg f "$failed" --rawfile all <(printf '%s' "$all") --rawfile ran <(printf '%s' "$ran") --arg runners "${SUITERUNNERS:-}" --arg sha "$1" \
    --slurpfile s <(printf '%s' "$suite") --slurpfile live <(printf '%s' "$ANYWAYLIVE") '
    def l: split("\n") | map(select(. != ""));
    $s[0] as $s | $live[0] as $p | ($p.files // {}) as $v
    # The files of a commit that the suite was to run.
    | def due: (l - ($runners | l)) as $a | if $s.of == [] then $a else $a - ($a - $s.of) end;
    # A retry or a search starts once each file has run: its chosen files are those that failed then.
    (if $p.stage == "retry" then ($v.chosen // []) - (($v.done // []) - ($v.failed // [])) else $v.failed // [] end) as $bad
    | (if $p.stage | IN("retry", "search") then [] else ($v.chosen // []) - ($v.done // []) end) as $left
    | (($f | l) + $bad + ($s.failed // []) | unique) as $failed
    | (if $s.sha == $sha then $s.ok // [] else [] end) as $ok
    | (if $s == null then [] elif $s.ended then $s.unrun else (($all | due) - $ok) + (($ran | due) - ($s.ok // [])) end) as $rest
    | {$failed, notRun: ($left + $rest - $failed | unique), $ok}')
}
# The line of the last full test run, when its commit holds a landing that origin lacks, and it is red, or is one of Push
# landed that did not end (state cut at its time limit, or error): the run that Push anyway names (canAnyway,
# .claude/dashboard/parts/push-anyway.js). Nothing else.
pushsuitered() { # <commit>
  local l s
  [ -s "$FULLTEST" ] || return 0
  l=$(jq -cs 'map(select(.kind == "run")) | last | select(.state == "failed" or (.push == true and (.state | IN("cut", "error"))))' "$FULLTEST") || return 1
  [ -n "$l" ] || return 0
  s=$(jq -r '.sha // ""' <<<"$l")
  ! git merge-base --is-ancestor "$s" "$1" 2>/dev/null || ! fullowed "$s" > /dev/null || printf '%s\n' "$l"
}
# Whether the last push since the one that reached origin failed in Conveyor's own push tests and its line names a test
# file, the only time the Foreman may skip the tests: true or false. A Push anyway that failed is the last push too, and
# none of Conveyor's tests failed in it. A push that ended with no line in the card records left its mark (pushopen(),
# lib/push.sh): only the mark of the push that runs now says nothing of the last one. The mark is read after the records,
# so a push that ends between the two reads makes no older failure the last one. A push that this command stopped
# (ANYWAYLIVE) gave no result: its stopped line and its mark do not count. Fails when that cannot be read.
anywaycause() {
  local own job pid='' start='' live
  live=$(jq -r '.job // ""' <<<"$ANYWAYLIVE") || return 1
  own=$(pushsince | jq --arg live "$live" "$PUSHOWNFAILED"'(if $live != "" and last.result == "stopped" then .[:-1] else . end) | last // {} | .result == "fail" and ownfailed != []') || return 1
  if [ "$own" = true ] && [ -e "$PUSHOPEN" ]; then
    job=$(cat "$PUSHOPEN") || return 1
    [ -z "$live" ] || [ "$job" != "$live" ] || { echo true; return; }
    { read -r pid; read -r start; } < <(jq -r --arg j "$job" 'select(.job == $j) | .pid, .procStarted' "$PUSHING" 2>/dev/null)
    p_alive "$pid" "$start" || own=false
  fi
  echo "$own"
}
# What Push anyway means for the files that pushtests() selected (its fs, sha, priorfailed and why). With Push anyway: 0,
# as none runs, with {failed, notRun} of them added to PUSHSKIP, or 2 when that could not be made (why). Any other push: 1,
# with the files on record that no later commit changed taken out of fs.
pushskips() {
  local held='' l
  if [ "${PUSHBY:-}" != anyway ]; then
    [ -s "$PUSHED.skipped" ] && [ ${#fs[@]} != 0 ] || return 1
    held=$(pushskipheld "$sha") || { echo "conveyor: $PUSHED.skipped could not be read, so the files that Push anyway skipped run too" >&2; return 1; }
    l=${#fs[@]}
    [ -z "$held" ] || mapfile -t fs < <(printf '%s\n' "${fs[@]}" | grep -vxF -f <(printf '%s\n' "$held"))
    [ "$l" = ${#fs[@]} ] || echo "conveyor: before the push of ${sha:0:12}, $((l - ${#fs[@]})) test file(s) do not run: Push anyway skipped them, and no landing changed them since" >&2
    return 1
  fi
  PUSHSKIP=$(printf '%s\n' "${fs[@]}" | jq -Rnc --arg sha "$sha" --arg prior "$priorfailed" --argjson was "$PUSHSKIP" --slurpfile live <(printf '%s' "$ANYWAYLIVE") '
      def l: split("\n") | map(select(. != ""));
      [inputs | select(. != "")] as $fs | $live[0] as $p | ($p.files // {}) as $f
      # What the stopped push ran, its failures too, which are in $was (pushskipfailed()). A pass on another commit says nothing of this one.
      | (if $p.sha != $sha then [] elif ($p.stage | IN("retry", "search")) then $fs else $f.done // [] end) as $ok
      | (($prior | l) + $was.failed | unique) as $failed
      | $was + {$failed, notRun: ($was.notRun + $fs - $failed - $ok - ($was.ok // []) | unique)}') && return 0
  why='the test files that Push anyway skips could not be read'
  return 2
}
# Keeps the files that Push anyway skipped out of the pre-push hook of a push of <commit>, for pushone(), whose skipheld,
# stage, opts and nohook it sets. The hook is given their list as the full suite is given the files its cache keeps
# (CONVEYOR_SUITE_CACHED, lib/fullcache.sh). A hook that does not name that variable cannot leave them out. Nothing tells
# before it runs whether it runs one, and one of them can hang, so the push then runs no hook; nor does it after the hook
# failed in those files alone (hookheld). Such a push needs the two quick checks (pushnohook()), and its test files then run
# before it also with the push check off (pushtests()).
# shellcheck disable=SC2034 # pushone()'s, read there and in pushtests()
pushhookheld() { # <commit>
  local hook why='it does not read CONVEYOR_SUITE_CACHED'
  stage=hook opts=() nohook=''
  skipheld=$(pushskipheld "$1") \
    || { echo "conveyor: $PUSHED.skipped could not be read, so the pre-push hook runs the files that Push anyway skipped too" >&2; skipheld=''; return 0; }
  [ -n "$skipheld" ] || return 0
  if [ -n "$hookheld" ]; then why='it failed in them alone'
  else
    hook=$(cd "$MAIN" && git rev-parse --git-path hooks/pre-push) && { [[ $hook == /* ]] || hook=$MAIN/$hook; } || hook=''
    # An unread path counts as a hook that cannot leave them out.
    [ -z "$hook" ] || { [ -x "$hook" ] && ! grep -qF CONVEYOR_SUITE_CACHED "$hook"; } || return 0
  fi
  stage=push opts=(--no-verify) nohook=1
  echo "conveyor: the pre-push hook cannot leave out the test files that Push anyway skipped ($why), so this push runs no pre-push hook" \
    | tee -a "${plog:-/dev/null}" >&2
}
# For pushtests() with the push check off, whose pass, due, why, c, n, sha and took it uses: 0 when files on record are
# due (pushskipdue()), which then run alone; 1 when none is, so no file runs; 2 when that could not be read.
# shellcheck disable=SC2034 # pass and due are pushtests()'s, read there
pushoffdue() {
  due=$(pushskipdue "$sha") || { why="$PUSHED.skipped could not be read, so the files of Push anyway that a landing changed are not known"; pushreadfail; return 2; }
  [ -z "$due" ] || { pass="$sha skipped"; return 0; }
  echo "conveyor: the push check is off (push.check, control push-check): no test file runs before the push" >&2
  return 1
}
# The files on record that a commit changed since the last pass noted of each, or since the push that skipped it, a line
# each: a pass says nothing of a later change. Not one that a release's suite passed, or that a later record holds. One
# whose commit is not in <commit> counts as changed.
pushskipdue() { # <commit>
  local held rows s f out=''
  local -A changed=()
  [ -s "$PUSHED.skipped" ] || return 0
  held=$(pushskipheld "$1") && rows=$(jq -r '. as $l | (.failed + .notRun) - .released | .[] | "\($l.passed[.] // $l.sha)\t\(.)"' "$PUSHED.skipped") || return 1
  while IFS=$'\t' read -r s f; do
    [ -n "$f" ] || continue
    if [ -z "${changed[$s]+x}" ]; then
      if git merge-base --is-ancestor "$s" "$1" 2>/dev/null; then changed[$s]=$'\n'$(pushskipsince "$s" "$1")$'\n' || return 1
      else changed[$s]=all; fi
    fi
    [[ ${changed[$s]} != all && ${changed[$s]} != *$'\n'"$f"$'\n'* ]] || out+=$f$'\n'
  done <<<"$rows"
  out=$(pushskiphas "$1" "$out") || return 1
  grep -vxF -f <(printf '%s\n' "$held" '') <<<"$out" || [ $? = 1 ]
}
# The files that a commit after <from> changed, a line each. Each commit is read, not the two ends: a file that one
# landing changed and a later one put back runs again.
pushskipsince() { # <from> <commit>
  git -c core.quotePath=false log -c --format= --name-only --no-renames "$1..$2" --
}
# Whether a pre-push hook failed in files of pushone()'s skipheld alone.
pushheldonly() { # <commit> <the hook's output>
  local fs
  [ -n "$skipheld" ] && fs=$(hookfiles "$1" "$2") && [ -n "$fs" ] && ! grep -qvxF -f <(printf '%s\n' "$skipheld") <<<"$fs"
}
# The files on record that <commit> holds, that no commit after the push that skipped them changed, and that passed
# nowhere since: a line each.
pushskipheld() { # <commit>
  local l s changed out=''
  [ -s "$PUSHED.skipped" ] || return 0
  while IFS= read -r l; do
    s=$(jq -er '.sha | strings' <<<"$l") || return 1
    git merge-base --is-ancestor "$s" "$1" || continue
    changed=$(pushskipsince "$s" "$1") || return 1
    out+=$(jq -r --arg c "$changed" '(.failed + .notRun) - (.passed | keys) - ($c | split("\n")) | .[]' <<<"$l")$'\n' || return 1
  done < "$PUSHED.skipped"
  pushskiphas "$1" "$out"
}
# The files on record that <commit> holds and that passed nowhere since, a line each, for the next run of the whole suite
# on it. With release, those that no release's suite passed since: a pass of another run does not stand for the release.
pushskiplist() { # <commit> [release]
  local l
  [ -s "$PUSHED.skipped" ] || return 0
  l=$(jq -r --arg of "${2:-}" '(.failed + .notRun) - (if $of == "release" then .released else .passed | keys end) | .[]' "$PUSHED.skipped") || return 1
  pushskiphas "$1" "$l"
}
# Those of <files> (a line each) that <commit> holds: a landing can have removed one.
pushskiphas() { # <commit> <files>
  local has
  has=$(git -c core.quotePath=false ls-tree -r --name-only "$1") || return 1
  grep -xF -f <(grep . <<<"$2") <<<"$has" || [ $? = 1 ]
}
pushskipsave() { # <the pushed commit>
  jq -e '.failed + .notRun != []' <<<"$PUSHSKIP" > /dev/null || return 0
  ( flock 9 && jq -c --arg s "$1" --arg t "$(clock)" --arg by "$ANYWAYBY" --arg why "$ANYWAYWHY" \
    '{sha: $s, time: $t, by: $by, why: (if $why == "" then null else $why end), failed, notRun, passed: {}, released: []}' <<<"$PUSHSKIP" >> "$PUSHED.skipped" ) 9>>"$PUSHED.skipped.lock"
}
# Notes as passed on <commit> each file on record that passed in a push's or a suite's run on it, when the push that
# skipped it is in that commit, and as released when <by> is release-prep or release. The line stays: it is the record of what was
# skipped and who skipped it.
pushskippass() { # <commit> <{"<file>": "ok" or "fail"}> <by>
  [ -s "$PUSHED.skipped" ] || return 0
  ( flock 9 || exit 1
    while IFS= read -r l; do
      s=$(jq -er '.sha | strings' <<<"$l") || exit 1
      if git merge-base --is-ancestor "$s" "$1"; then
        l=$(jq -c --slurpfile r <(printf '%s' "$2") --arg sha "$1" --arg by "$3" '(.failed + .notRun | map(select($r[0][.] == "ok"))) as $ok
          | .passed += ($ok | map({(.): $sha}) | add // {}) | if $by | IN("release-prep", "release") then .released = (.released + $ok | unique) else . end' <<<"$l") || exit 1
      fi
      printf '%s\n' "$l"
    done < "$PUSHED.skipped" > "$PUSHED.skipped.new" && mv -f "$PUSHED.skipped.new" "$PUSHED.skipped" ) 9>>"$PUSHED.skipped.lock"
}
