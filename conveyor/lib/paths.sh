# SPDX-License-Identifier: Apache-2.0
# The installs (plan section 7): `install <commit>` puts that commit in VERSIONS/<commit>, read-only. OWN is the
# commit this process runs: its version folder's name when it runs from an install, empty when it runs from a checkout.
# A loop that runs from an install restarts on the commit the pack pins; a `serve` run from a checkout restarts on the
# checkout's code once its HEAD moves to a commit that changes engine code (stale(), lib/install.sh); past one that
# changes none, RAN moves to it with no restart (samecode()). RAN is the commit this process runs: OWN, or the checkout's
# HEAD read here, before bash reads the rest of this file, so a commit that lands while the engine is read is newer
# than RAN and restarts the loop. RAN is empty when the engine's folder is in no git checkout. The engine's test run
# reads its engine folder's HEAD once (CONVEYOR_HERE_DIR, CONVEYOR_HERE_HEAD, tests/lib.sh): an engine a case starts
# from that same folder takes RAN from it and starts no git; one from any other folder (an install, a case's copy)
# reads its own HEAD. FOLLOW is set for a `serve` run from a checkout (run()).
VERSIONS=${XDG_DATA_HOME:-$HOME/.local/share}/conveyor/versions; OWN=''; RAN=''; FOLLOW=''
vat=$(cd "$VERSIONS" 2>/dev/null && pwd -P); up=${HERE%/*}; [ "$vat" != "${up%/*}" ] || [ -z "${up%/*}" ] || OWN=${up##*/}
RAN=$OWN; [ -n "$OWN" ] || { [ -n "${CONVEYOR_HERE_DIR:-}" ] && [ "$HERE" = "$CONVEYOR_HERE_DIR" ] && RAN=${CONVEYOR_HERE_HEAD:-}; } \
  || RAN=$(git -C "$HERE" rev-parse -q --verify HEAD 2>/dev/null) || RAN=''
# The main checkout is CONVEYOR_MAIN when it is set. If not, it is the checkout of the folder the command is called in
# for these commands: `setup`, `doctor`, `foreman`, `lane`, `take`, `board`, `lint` and `size`, which are for the
# project they are called in (the plugin copy runs them before the project has an engine, `board` runs from an install,
# read-only, in the project's checkout, `lane` called in the fast lane acts for that lane's main checkout, and `lint`
# called in a card's worktree reads that worktree's main checkout, as `size` does),
# and `auto` and
# `wording`, which the plugin's commands run. It is that checkout for every command too when the engine runs from an
# install, or from a folder in no git checkout (RAN empty), such as the plugin copy that Claude Code installs from a
# marketplace. Any other command is for the checkout the engine is in. When the folder looked in is in no git
# checkout, the command stops and names that folder: no path is made from an empty name. So too when the checkout found
# is an install folder (VERSIONS/<commit>, a clone of its own, read-only): it is never a project.
mainat=$HERE
[[ ${1:-} =~ ^(setup|doctor|foreman|lane|take|board|lint|size|auto|wording)$ ]] || [ -n "$OWN" ] || [ -z "$RAN" ] && mainat=$(pwd)
MAIN=${CONVEYOR_MAIN:-}
[ -n "$MAIN" ] || { MAIN=$(git -C "$mainat" rev-parse --path-format=absolute --git-common-dir 2>/dev/null) && [ -n "$MAIN" ] && MAIN=$(cd "$MAIN/.." && pwd -P) && [ -n "$MAIN" ]; } \
  || { echo "conveyor: the project's main checkout cannot be found: $mainat is in no git checkout; run conveyor.sh in the project's checkout, or name it in CONVEYOR_MAIN" >&2; exit 1; }
[ -n "${CONVEYOR_MAIN:-}" ] || [ -z "$vat" ] || [ "${MAIN%/*}" != "$vat" ] \
  || { echo "conveyor: the project's main checkout cannot be found: $MAIN is an install folder; run conveyor.sh in the project's checkout, or name it in CONVEYOR_MAIN" >&2; exit 1; }
# A project whose pack follows the plugin's main or its releases (plugin.follow) has its current engine on this machine
# in ENGINE, in the main checkout's git folder, so no worktree, card or commit carries it: {commit: the newest commit
# taken, release: its tag (following releases), taken: the commits taken here, oldest first, refused: {commit,
# reason, since, release} while the newest commit of main (or newest release) failed its check, head: {commit, name}
# the newest commit the last take read, worked: the time of the last take that worked (take(), lib/install.sh)}. shim.sh reads the same file.
ENGINE=$MAIN/.git/conveyor-engine.json
# The log of the takes shim.sh starts beside a hook, one JSON line each (shim.sh names the fields): stalenote() reads it.
# shellcheck disable=SC2034 # read by lib/install.sh, which conveyor.sh sources beside this file
ENGINELOG=$MAIN/.git/conveyor-engine.log
# The files outside the installs that name one by its path (a research lane's settings, written by lanes/research.sh;
# the machine's service, by install-service), one a line: prune() keeps each install one of them still names.
USES=${VERSIONS%/*}/uses
# The per-user default Conveyor version pointer (default_version_set(), lib/install.sh): holds `versions/<40-hex>/`
# and is listed in USES so older prune() implementations protect its commit automatically.
# shellcheck disable=SC2034 # read by lib/install.sh, which conveyor.sh sources beside this file
DEFAULT_VERSION=${VERSIONS%/*}/default-version
# The main checkouts of the projects that follow the plugin on this machine, one a line, each listed by its own take
# (taken(), which setup runs too): prune() keeps every install one of them names in its ENGINE, also when the host
# file of the project pruning does not list it.
# shellcheck disable=SC2034 # read by lib/install.sh, which conveyor.sh sources beside this file
FOLLOWERS=${VERSIONS%/*}/followers
# The Foreman folders of this machine, one a line, each listed by its own waiter as it starts (foreman/waiter.sh):
# prune() keeps the commit each live waiter names in its waiter.pid, also for a project no list above names, or one
# whose Foreman folder is not where its state folder is guessed.
# shellcheck disable=SC2034 # read by lib/install.sh, which conveyor.sh sources beside this file
FOREMEN=${VERSIONS%/*}/foremen
# The Board's own virtualenv (the page server's Python, dashboard.sh's BOARD_PY): setup fills it from requirements.txt
# with every hash checked, never the system Python; setup and doctor check each package in BOARD_PKGS.
BOARD_VENV=${XDG_DATA_HOME:-$HOME/.local/share}/conveyor/board-venv
BOARD_REQ=$HERE/../.claude/scripts/requirements.txt
# shellcheck disable=SC2034 # read by lib/setup.sh, which conveyor.sh sources beside this file
BOARD_PKGS='pyotp segno cryptography wsproto h11'
# The state folder and the cards folder (plan section 12): the one place either is resolved. Every other reader asks
# `conveyor.sh state-dir`. A blocked card's kept work is under the state folder, in kept/<card>; its blocked line
# names that folder relative to the state folder. The state folder is the host file's stateDir for the checkout the
# host file's main names, else its first record's (for every checkout when it names neither); any other checkout on
# the host (another record) keeps its own conveyor/state, so no record reads or changes another's cards or control
# record. With a host file that names no stateDir, it is the checkout's conveyor/state. A host file that is there but cannot be read
# as JSON stops every command: it may name another folder, so the checkout's is never taken in its place.
# It is absent only as p_absent (lib/portable.sh) reads it; anything else in the way (a link that cannot be followed, a
# file) is read, and fails.
HOST=${XDG_CONFIG_HOME:-$HOME/.config}/conveyor/host.json; ST=
nohost() { p_absent "$HOST"; }
if ! nohost; then
  # doctor goes on, and names the host file among what is wrong.
  own='(.main // (.records | arrays | .[0] | objects | .main) // null)'
  hm=$(jq -r "$own"' // "" | strings' "$HOST" 2>/dev/null) && [ -n "$hm" ] && hm=$(cd "$hm" 2>/dev/null && pwd -P) || hm=
  ST=$(jq -er --arg m "$MAIN" --arg r "$hm" --arg p "$(cd "$MAIN" 2>/dev/null && pwd -P)" "$own"' as $o | if $o == null or $o == $m or ($r != "" and $r == $p) then .stateDir // "" else "" end' "$HOST") || [ "${1:-}" = doctor ] || { echo "conveyor: the host file $HOST cannot be read: the state folder cannot be named" >&2; exit 1; }
  # Two checkouts with one state folder (the stateDir and another checkout's own conveyor/state, or two other
  # checkouts' conveyor/state) would share one control record: every command stops, for every checkout.
  # A state folder is compared as the folder it leads to, also before it is made: its links, and the links of the
  # folders above it, are followed as far as they lead, and a `..` after a folder not made yet is taken away
  # (a link to the stateDir is that folder).
  mapfile -t hp < <(jq -r '(.stateDir // "" | strings), (.records | arrays | .[] | objects | .main | strings)' "$HOST" 2>/dev/null)
  # The host main's state folder (the stateDir, or its own conveyor/state when the host file names none), when that
  # checkout is there; the other checkouts are compared with each other either way.
  declare -A whose=(); [ -z "$hm" ] || whose[$(p_realpath "${hp[0]:-$hm/conveyor/state}")]=$hm
  for m in "${hp[@]:1}" "$MAIN"; do
    p=$(cd "$m" 2>/dev/null && pwd -P) && [ "$p" != "$hm" ] || continue
    q=$(p_realpath "$p/conveyor/state")
    [ "${whose[$q]:-$p}" != "$p" ] || { whose[$q]=$p; continue; }
    [ "${1:-}" = doctor ] || { echo "conveyor: the host file $HOST gives the checkouts ${whose[$q]} and $p one state folder, $q: give each its own" >&2; exit 1; }
  done
fi
ST=${ST:-$MAIN/conveyor/state}
# The project's name (docs/setup.md, Run: one Conveyor per machine): the repo of the host file's record whose main is this
# checkout (links followed), else the checkout's folder name. Every card line, health and the snapshot carry it.
REPO=$(jq -r '.records | arrays | .[] | objects | select((.repo | type == "string") and (.main | type == "string")) | "\(.repo)\t\(.main)"' "$HOST" 2>/dev/null \
  | while IFS=$'\t' read -r r m; do [ "$m" = "$MAIN" ] || [ "$(cd "$m" 2>/dev/null && pwd -P)" = "$(cd "$MAIN" 2>/dev/null && pwd -P)" ] && { echo "$r"; break; }; done)
REPO=${REPO:-${MAIN##*/}}
RTAG=${REPO//[^A-Za-z0-9._-]/-} # the name as a file name
# Per-project folder outside the checkout for cached engine code and Board files (issue #3990), so conveyor/state/
# holds only records and no .js/.mjs/.cjs/.ts file inside the checkout. Keyed by the resolved checkout path so two
# checkouts with the same repo name never share a folder. Computed lazily so other commands add no process spawns.
projectdata() {
  local mp h base=${XDG_DATA_HOME:-$HOME/.local/share}/conveyor/projects
  mp=$(p_realpath "$MAIN") || return 1
  h=$(printf '%s' "$mp" | p_sha256) || return 1
  printf '%s/%s-%s\n' "$base" "$RTAG" "${h:0:12}"
}
codecachedir() { local d; d=$(projectdata) && printf '%s/codecache\n' "$d"; }
dashboarddir() { local d; d=$(projectdata) && printf '%s/dashboard\n' "$d"; }
# Removes the legacy $ST/codecache folder inside the checkout once no card reads or writes it. Leaves a symlink alone
# and skips removal when .use or .lock is held.
legacy_codecache_drop() {
  local d=$ST/codecache
  [ -d "$d" ] && [ ! -L "$d" ] || return 0
  if [ -f "$d/.use" ] && [ -f "$d/.lock" ]; then
    ( flock -n 8 && flock -n 9 || exit 1; rm -rf -- "$d" ) 8<"$d/.use" 9<"$d/.lock" 2>/dev/null || :
  elif [ -f "$d/.use" ]; then
    ( flock -n 9 || exit 1; rm -rf -- "$d" ) 9<"$d/.use" 2>/dev/null || :
  elif [ -f "$d/.lock" ]; then
    ( flock -n 9 || exit 1; rm -rf -- "$d" ) 9<"$d/.lock" 2>/dev/null || :
  else
    rm -rf -- "$d" || :
  fi
}
# The name in a card id (c<second>-<CTAG>-<issue>): letters, digits and hyphens only, as every reader of a card id
# takes it (jq/rows.jq, from: the blocked card a card resumes, and with it the time of its earlier tries).
CTAG=${REPO//[^A-Za-z0-9]/-}
# The cards folder (worktrees, claims, live files and the push workspace) is conveyor-cards beside the checkout; when
# another record's checkout is in the same folder, it is conveyor-cards-<repo>, so no two projects share one.
#
# The folder's name is chosen once, by the first command that makes the folder, and kept in the state folder: a
# project added or taken away beside a project whose loop runs would else give that project's next commands another
# folder than the one its loop writes to, and health and watch would not see its live cards.
CARDS=${CONVEYOR_CARDS:-$(dirname "$MAIN")/conveyor-cards}
CARDSNAME=$ST/cards-folder
# A worktree of the main checkout gone (a session's read-only copy, the mutation check's copy): made writable again,
# then removed, its folder too, and git's entry pruned, git run from MAIN. Here, as every command loads this file: the
# Test actions (lib/testaction.sh) and the card's end (mutclear(), lib/push.sh) both call it.
tadrop() { [ ! -d "$1" ] || chmod -R u+w "$1" 2>/dev/null; git -C "$MAIN" worktree remove --force "$1" 2>/dev/null; rm -rf "$1"; [ "${2:-}" = defer ] || git -C "$MAIN" worktree prune 2>/dev/null; } # <worktree> [defer prune]
# The decision file a build session writes in its worktree to ask the owner (rules/card-core.md, lib/decision.sh). It is
# never part of a change: session() and block() (lib/push.sh) remove it.
# shellcheck disable=SC2034 # read by lib/decision.sh, lib/push.sh and lib/session.sh
ASKFILE=.conveyor/decision.json
# The cards whose decision `decide` answered and whose own process has not read the answer yet, a card id a line: each
# <card>.answered mark of CARDS (decideanswer(), lib/decision.sh) whose worktree no longer holds ASKFILE, as decide
# leaves it. While the card waits, ASKFILE is there, so a mark that decide did not write (an older answer's, or a
# session's write) hides no question. Read by health's asks (lib/views.sh) and each snapshot read (commands/snapshot.sh).
answeredmarks() {
  local f
  for f in "$CARDS"/*.answered; do
    [ -f "$f" ] && [ ! -e "${f%.answered}/$ASKFILE" ] || continue
    f=${f##*/}; printf '%s\n' "${f%.answered}"
  done
}
# The name kept in the file $1, when it is a cards folder's name: anything else in the file is no name kept.
keptcards() { local k; IFS= read -r k < "$1" && [[ $k =~ ^conveyor-cards(-[A-Za-z0-9._-]+)?$ ]] && printf '%s\n' "$k"; } 2>/dev/null
# The name chosen when none is kept. Beside another record's checkout it is never a name that record keeps: a
# record renamed keeps the folder of its old name, and a project added under that old name takes the next one free
# (conveyor-cards-<repo>-2, -3 and on). Another record's state folder is found as this one's is, above.
choosecards() {
  local me up m p s k n=1 name=conveyor-cards-$RTAG taken=' ' beside=''
  me=$(cd "$MAIN" 2>/dev/null && pwd -P); up=$(cd "$MAIN/.." 2>/dev/null && pwd -P)
  while IFS= read -r m; do
    p=$(cd "$m" 2>/dev/null && pwd -P) && [ "$p" != "$me" ] && [ "$(cd "$m/.." 2>/dev/null && pwd -P)" = "$up" ] || continue
    beside=1; s=$p/conveyor/state; [ "$p" != "${hm:-}" ] || s=${hp[0]:-$s}
    ! k=$(keptcards "$s/cards-folder") || taken+="$k "
  done < <(jq -r '.records | arrays | .[] | objects | .main | strings' "$HOST" 2>/dev/null)
  [ -n "$beside" ] || { echo conveyor-cards; return; }
  while [[ $taken = *" $name "* ]]; do n=$((n + 1)); name=conveyor-cards-$RTAG-$n; done
  echo "$name"
}
[ -n "${CONVEYOR_CARDS:-}" ] || CARDS=$(dirname "$MAIN")/$(keptcards "$CARDSNAME" || choosecards)
STATE=$ST/cards.jsonl
RETRIED=${STATE%/*}/retried.jsonl # the lines of blocked cards that `retry` took out of the card records
# shellcheck disable=SC2034 # read by lib/mainred.sh and lib/heals.sh, which conveyor.sh sources beside this file
MAINRED=${STATE%/*}/mainred.json # the fix card of each red main commit (mainred(), lib/mainred.sh)
# shellcheck disable=SC2034 # read by lib/run.sh, which conveyor.sh sources beside this file
SPEEDRETRIED=${STATE%/*}/speedretried.jsonl # the cards an older speed check blocked that the loop retried (speedretry())
# shellcheck disable=SC2034 # read by lib/testaction.sh, lib/relscan.sh and the files they load, which conveyor.sh sources beside this file
TESTACTS=${STATE%/*}/testactions # the Tests page's sessions, cards and patterns (lib/testaction.sh)
# shellcheck disable=SC2034 # read by lib/replay.sh and lib/snapshot.sh, which conveyor.sh sources beside this file
REPLAYS=${STATE%/*}/replays.jsonl # each judge replay study the owner ran: its result and its own usage (replay())
# shellcheck disable=SC2034 # read by commands/mockup.sh and lib/mockup.sh, which conveyor.sh sources beside this file
MOCKUPS=$ST/mockups # each issue's approved mockup, <issue>.html (mockupput(), commands/mockup.sh; cardmockup(), lib/mockup.sh)
# shellcheck disable=SC2034 # read by commands/parts.sh and lib/card.sh
FILEDPLANS=$ST/plans-filed # each approved plan, <sha>.md (planissues(), commands/parts.sh; cardopen(), lib/card.sh)
# shellcheck disable=SC2034 # read by lib/whole.sh, which lib/slices.sh sources; the snapshot reads it too (wholefailed(), pylib/snapshot/parts.py)
WHOLE=${STATE%/*}/whole.jsonl # each parent's whole-feature review, a line once it has ended (wrlocked(), lib/whole.sh)
# shellcheck disable=SC2034 # read by lib/fulltest.sh, lib/fullfix.sh, lib/fullstop.sh, lib/fulllimit.sh and lib/issues.sh
FULLTEST=${STATE%/*}/fulltest.jsonl # each full-suite run and push anyway (fullline(), lib/fulltest.sh; issuesreadput(), lib/issues.sh)
# The card records' lines the record check refused, set aside (quarantine(), views.sh): {line, field, time, record}.
# shellcheck disable=SC2034 # read by lib/views.sh, which conveyor.sh sources beside this file
QUARANTINE=${STATE%/*}/quarantined.jsonl
READ=$STATE; READ_OLD=$RETRIED          # what the readers read: these two files, or the snapshot's one copy of each
CONTROL=${STATE%/*}/control.json  # the control record; the snapshot reads its own copy of this too
# Each hold of the control record dropped, one line each: {at, issue, by: who or what dropped it} (ctlput(), lib/control.sh).
# shellcheck disable=SC2034 # read by lib/control.sh, which conveyor.sh sources beside this file
HOLDLOG=${STATE%/*}/holds-dropped.jsonl
# The slices a withdrawal held that no one held before it, {"<issue>": the time of the hold} (splitfence(),
# lib/splithelpers.sh): a later card that keeps one queues it again (splitplace(), lib/slices.sh); a hold of anyone else stays.
# A `control hold` of one takes its note away, as the hold is then the holder's (splitunnote(), lib/control.sh).
# shellcheck disable=SC2034 # read by lib/splithelpers.sh and lib/control.sh, which conveyor.sh sources beside this file
SPLITHELD=${STATE%/*}/split-held.json
# The issues held for their card's question that no one held before it, {"<issue>": "<card>"} (askhold(),
# lib/control.sh): a retry not the owner's, after the owner's decision, releases such a hold (retryagain(),
# commands/retry.sh). Another hold of an issue notes it "" (askother()), and a release takes its note away
# (askunnote()). An issue with no note was held by none of these since this file came in (an engine before it).
# shellcheck disable=SC2034 # read by lib/control.sh and commands/retry.sh, which conveyor.sh sources beside this file
ASKHELD=${STATE%/*}/ask-held.json
# The body of each issue not the owner's as it was when the owner released it, <n>.md (`control release`,
# lib/control.sh): the Board's "Show the change" shows it beside the body now. The pick removes it once the issue is closed and its release has no sum, unless a card split it (rehold(), lib/pick.sh).
# shellcheck disable=SC2034 # read by lib/control.sh, lib/pick.sh and lib/snapshot.sh, which conveyor.sh sources beside this file
RELBODIES=${STATE%/*}/released-bodies
# What the running loop makes of the control record: {pid, started (p_started: with pid, it names the loop's
# process; watch.py tells by it whether the loop runs), state, reason, commit (RAN: the commit it started on, null
# when none is known), checkout (the folder its script runs from when that is a checkout, else null), blockRun (the
# issues of the cards blocked in a row) and blockPause (the reason its picks are paused for them, else null:
# lib/blockrun.sh)}, written when it changes. The loop
# may run older code than health's, which then reads the record another way; health takes the loop's word that it
# picks nothing.
SAYS=${STATE%/*}/loop.json
# What loop.json (SAYS) says of its loop now: 0 when the process it names runs and started when it says (p_alive), 1
# when that process is gone or the pid now runs a process started at another time, 2 when it says nothing (no
# loop.json, or another shape). Only the shape the loop writes is read (turnsay() and sayself(), lib/run.sh:
# {"pid":<n>,"started":"<ps lstart>",...}, jq -c). A loop killed alone leaves its cards' processes, forks of it that
# hold its run lock, so the lock is held with no loop (issue 2710): health and the snapshot (healthin.loopruns() too)
# read a lock held under a gone loop as no loop, and run() ends those processes (runreap()).
saysloop() {
  local lj
  { lj=$(< "$SAYS"); } 2>/dev/null && [[ $lj =~ ^\{\"pid\":([1-9][0-9]*),\"started\":\"([^\"\\]+)\"[,}] ]] || return 2
  p_alive "${BASH_REMATCH[1]}" "${BASH_REMATCH[2]}"
}
# The declined list: every review finding that is not built, one line each: {id, time, card, issue, finding, by (who
# declined it: code, judge or owner), why, kind (when the reason has one), repo}, ruled (when the latest ruling was
# made) and was (the rulings it replaced: [{time, by, why, kind}], oldest first) once it was declined under another
# kind, built (the issue filed for it) once the owner asked for it to be
# built after all, and dismissed ({time, by}) once it was dismissed from the Board's panel (declined(), declinedbuild(),
# declineddismiss()).
DECLINED=${STATE%/*}/declined.jsonl
# The self-heals list: every finding the judge sorted as self-heals, cleanup or already guarded that is not built on
# its own, and each harm finding parked there by FUCAP or FULOW (healsadd(), lib/followups.sh), one line each: {id,
# time, card (the card it came from, or #<issue> for an issue with no card named), issue, repo, area (the area label,
# or null), finding, why (the judge's reason, or FUCAP or FULOW), effect (its kind: self-heals, cleanup, already
# guarded or harm), from: review or sort}, and batched (the issue number or card id of
# the batch card filed for it: healsbatch(), lib/heals.sh), and seen (when the finding was last seen again, healsadd())
# and sightings (how many times it was seen again, healsagain(), lib/healslist.sh).
# shellcheck disable=SC2034 # read by lib/followups.sh, lib/heals.sh and lib/snapshot.sh, which conveyor.sh sources beside this file
SELFHEALS=${STATE%/*}/selfheals.jsonl
# Its mark, a file holding the line HEALSPARKEDAS: the first fix that marks the list's parked findings as harm ran
# (healsparked(), lib/heals.sh), so later upkeep jobs run it with no waits. A mark that holds anything else (an empty one, as older code wrote it before a
# `land-branch` card on that code could still write a parked finding) is not one: the fix runs again.
# shellcheck disable=SC2034 # read by lib/heals.sh, which conveyor.sh sources beside this file
HEALSPARKED=${STATE%/*}/selfheals.parked HEALSPARKEDAS=2
# Its mark, a file holding the line 1: the one-time pass that asks the judge the way of healing (heal) of each open
# self-heals entry that has none had every call answered (healsrejudge(), lib/healsrejudge.sh), so the loop never runs it again.
# HEALSHEALTRY: an empty file, touched when a pass failed; the pass does not run again within the hour after its time.
# shellcheck disable=SC2034 # read by lib/healsrejudge.sh, which conveyor.sh sources beside this file
HEALSHEALED=${STATE%/*}/selfheals.healed HEALSHEALTRY=${STATE%/*}/selfheals.healtry
# The pass that closes the open self-heals entries main now fixes, after landings (healsfixed(), lib/healsrejudge.sh):
# HEALSFIXEDMARK the time of the last landed card record it finished and each card of that second it finished (`<time> <card>...`; a
# line of that second counts as done only when the mark names its card), then `<card> <id>`, one a line, for
# each entry it already asked of a landed card it did not finish, when a pass could ask only part of them (healsfixedpick()); HEALSFIXEDTRY an empty file touched when
# a pass failed (no pass within the hour after its time); HEALSFIXEDLOCK its lock, so one pass runs at a time.
# shellcheck disable=SC2034 # read by lib/healsrejudge.sh, which conveyor.sh sources beside this file
HEALSFIXEDMARK=${STATE%/*}/selfheals.fixedmark HEALSFIXEDTRY=${STATE%/*}/selfheals.fixedtry HEALSFIXEDLOCK=${STATE%/*}/selfheals.fixed.lock
# `conveyor.sh heals check` (healscheck(), lib/healscheck.sh): HEALSCHECK the record of the last check (the snapshot's
# selfheals.check, pylib/snapshot/heals.py), HEALSCHECKLOCK the lock its runner holds while it runs (one check at a
# time), HEALSCHECKLOG its runner's output, HEALSCHECKFAILED the folder of the last failed check's failed call (its
# ask, out and err).
# shellcheck disable=SC2034 # read by lib/healscheck.sh, which commands/heals.sh sources beside this file
HEALSCHECK=${STATE%/*}/healscheck.json HEALSCHECKLOCK=${STATE%/*}/healscheck.lock HEALSCHECKLOG=${STATE%/*}/healscheck.log HEALSCHECKFAILED=${STATE%/*}/healscheck-failed
# `conveyor.sh heals fix` (healsfix(), lib/healsfix.sh): HEALSFIX the record of the last run (with healsfix-<run
# id>.jsonl beside it, the snapshot's selfheals.fix, pylib/snapshot/heals.py), HEALSFIXLOG its runner's output. Its
# runner holds HEALSCHECKLOCK, so one fix or check runs at a time.
# shellcheck disable=SC2034 # read by lib/healsfix.sh, which commands/heals.sh sources beside this file
HEALSFIX=${STATE%/*}/healsfix.json HEALSFIXLOG=${STATE%/*}/healsfix.log
# The one-time mark of the entries the check of 3 Dec 2026 found fixed, which the owner dropped by hand
# (healscheck1203(), lib/healsrejudge.sh): HEALSCHECK1203 their reasons, a line {id, file, why} each; HEALSCHECK1203DONE
# an empty file, written once the mark ran, so the loop never reads them again.
# shellcheck disable=SC2034 # read by lib/healsrejudge.sh, which conveyor.sh sources beside this file
HEALSCHECK1203=${STATE%/*}/healscheck-20261203-fixed.jsonl HEALSCHECK1203DONE=${STATE%/*}/healscheck-20261203.done
# The entries that left the self-heals list because nobody fixed or saw them again for the rules.healsdays days
# (healsexpire(), lib/heals.sh), or that the owner dropped or moved up to harm (healsdiscard(), healsharm()): each is its
# list line with dropped: {time, why: expired, dropped or harm, and filed (the card a harm one was filed as)}. An entry of the self-heals
# list or the docs list that main fixed leaves with why fixed and filed, the card that fixed it (healsfixed(), healsbatchgone(), lib/healsrejudge.sh), and batch: the batched of the batch card whose end moved it, or false when no batch card did. Kept, not erased: the same
# finding found again takes its line back to the list (healsadd(), lib/followups.sh). Written under the list's lock.
# shellcheck disable=SC2034 # read by lib/followups.sh and lib/heals.sh, which conveyor.sh sources beside this file
HEALSDROPPED=${STATE%/*}/healsdropped.jsonl
# The docs list: every finding the judge sorted as docs drift, its lines as the self-heals list's (effect: docs drift).
# No entry expires (the expiry of healsexpire() reads the self-heals list alone): a docs sweep card of its area (healsbatch() docs, lib/heals.sh) holds it, filed from the Board or
# by the loop (healssweep()), and it leaves as fixed when that card ends with its work on main (healsbatchgone(), lib/healsrejudge.sh, at each healsexpire()).
# shellcheck disable=SC2034 # read by lib/followups.sh, lib/heals.sh and lib/snapshot.sh, which conveyor.sh sources beside this file
DOCSDRIFT=${STATE%/*}/docsdrift.jsonl
# Each sort of the queued follow-up cards and open finding issues (healssort(), lib/heals.sh), one line a run: {time,
# ended, judge: {model, failed} as judgecall() printed it, items: [{card or issue, finding, effect, why, entry, done}]}.
# shellcheck disable=SC2034 # read by lib/heals.sh, lib/run.sh and lib/snapshot.sh, which conveyor.sh sources beside this file
HEALSSORT=${STATE%/*}/healssort.jsonl
# Where each open issue was last seen and since when: {"<issue>": {col: held, queue or belt, at, seen, other, by}}; seen
# is when that was known, other that the snapshot saw something besides your hold or a rule keep it in Held, by what a
# rule of the control record reads of it (labels, fu: a follow-up, p: its priority), and left when `control release`
# took it out of Held (a release of an issue something else holds, a rule as the record now stands among it, does not). No step records a move
# between Held and Queue: a snapshot dates the moves it sees (movedsaw(), pylib/snapshot/snaptail.py), and `control hold` and `release` their own
# (movedhold). Each writes it under the lock.
MOVED=${STATE%/*}/moved.json
# The whole of the lists the snapshot cuts to their newest SNAPKEEP (lib/snapshot.sh), as the last snapshot left them:
# {landed, metrics: {cards, origins}, cost: {cards, unpriced}, declinedRest, pushedCards}, with metrics.origins the card
# origins of the 24 hours and the 7 days ({h24, d7}: byOrigin of the snapshot's rates). `conveyor.sh history` reads
# declinedRest from HISTORY.declined-<version> under HISTORY.lock and prints the joined lists.
# shellcheck disable=SC2034 # read by lib/snapshot.sh, which conveyor.sh sources beside this file
HISTORY=${STATE%/*}/history.json
# In addition to the two required fields below, a row can have account, resetsAt, fiveHourPct and fiveHourResetsAt.
LIMIT=${STATE%/*}/limit.jsonl     # the Claude weekly limit readings taken for the guard: {time, pct}
# The reading is the account's whose folder reading() sets CLAUDE_CONFIG_DIR to (ACCT's, else the default login's). It
# keeps and honours the account's 429 deadline in the machine's one folder the Board's reads use too: asked with none,
# every LIMIT_TTL whatever wait a 429 named, it kept the account refused for days, the Board's reads with it.
# Run as bash -c with CODE in its environment, so it reads the copy the card runs (CODE, below).
# shellcheck disable=SC2034 # read by lib/control.sh (reading()), which conveyor.sh sources beside this file
LIMIT_CMD=${CONVEYOR_LIMIT_CMD:-'python3 "$CODE/../.claude/scripts/dashboard_limit.py" fetch "$CLAUDE_CONFIG_DIR" "${XDG_CACHE_HOME:-$HOME/.cache}/conveyor/accounts"'}
# The engine folder the engine's Python, jq, JSON, schema, .mjs and tools/ files are read from by path (pylib/*.py, as
# PYTHONPATH for PYMOD, lib/records.sh; .claude/scripts/dashboard_limit*.py beside it; jq/, schema/, tools/, the guard
# hooks and the JSON files below): this folder, or a card's own copy of the commit it runs when that is not the
# checkout's (cardload(), lib/install.sh), which a later landing moves on. CONVEYOR_CODE is that copy as codeload()
# (lib/card.sh) loads the card's files, so the paths set below name it; git -C "$HERE" and the loop's reads stay on HERE.
# shellcheck disable=SC2034 # read by lib/records.sh, lib/claim.sh, lib/control.sh and the other files conveyor.sh sources beside this one
CODE=${CONVEYOR_CODE:-$HERE}
# Whether the plugin folder this engine is in is a clone of its own lives in ownclone() (lib/portable.sh), sourced by
# conveyor.sh and dashboard.sh before this file and lib/install.sh.
# jqran <variable> <file in jq/>: sets <variable> to that jq program file's text at RAN, the commit this process loaded,
# read once per commit and kept in JQRAN (key <RAN>:<file>). A program run with shell defs the process loaded must be
# the file of that same commit: a loop from its checkout, once a landing moves the checkout past RAN, reads the file
# from git (git show RAN:conveyor/jq/<file>), as the new file may use a def the old shell does not give (#2645): a
# landing writes the new files before it moves HEAD, so the checkout's own files are never read. An install, a card's
# copy of its commit (CODE not HERE) and a folder in no clone of its own (ownclone(), above) read the file from disk: their
# folder does not change under them. A read kept in a subshell is lost with it: the loop reads the files its picks and
# cards run in its own shell as it starts (run(), lib/run.sh), and samecode() (lib/install.sh) moves them to the RAN
# it moves to (jqranmove), so its subshells find them kept.
declare -gA JQRAN=()
jqran() {
  local _k=$RAN:$2 _t
  if [ -z "${JQRAN[$_k]+x}" ]; then
    if [ -z "$OWN" ] && [ -n "$RAN" ] && [ "$CODE" = "$HERE" ] && ownclone; then
      _t=$(git -C "$HERE" show "$RAN:conveyor/jq/$2" 2>/dev/null) || { echo "conveyor: the jq program file conveyor/jq/$2 cannot be read at this loop's commit $RAN" >&2; return 1; }
    else _t=$(<"$CODE/jq/$2") || return 1; fi
    JQRAN[$_k]=$_t
  fi
  printf -v "$1" '%s' "${JQRAN[$_k]}"
}
# jqranmove <from commit> <to commit>: the texts jqran() kept for one commit, kept for the other too, for a RAN that
# moves to a commit with the same jq files (samecode(), lib/install.sh), so no subshell reads them again.
jqranmove() {
  local _k
  for _k in "${!JQRAN[@]}"; do [[ $_k != "$1:"* ]] || JQRAN[$2:${_k#"$1:"}]=${JQRAN[$_k]}; done
}
# The Claude accounts of this host: the host file's accounts, each {name, configDir}, a Claude config folder already
# signed in on this host (CLAUDE_CONFIG_DIR=<folder> claude, then sign in). The control record's account (the
# builder's) and reviewAccount (a Claude reviewer's; none: the builder's) name one; none is the host's default login.
# ACCT and RACCT are the names in use: a card sets them once, as it starts, from the record the loop's guard read
# (pick waits for the next wake when the record's accounts changed since), so a change of the record reaches the cards started
# after it and never one in flight; the guard reads every account the next card will use (guardread). RACCT is set
# only when the reviewer is Claude as the card starts and its review account is another than ACCT: only then did the
# guard read it, so a card whose reviewer is changed to Claude while it runs reviews on its builder's account, which
# the guard read, never on a review account nobody read. Only the name is ever recorded, never the account's email.
ACCT=''; unset RACCT
acctdir() { # <name>: that account's folder (~/ or a relative path is under the user's home, as the Board reads it, so the
  # guard and a session in a card's worktree read the same folder); fails for a name the host file does not list.
  # pylib.control finds it (folder() of pylib/control/routes.py: ctlask, lib/control.sh); acctdirjq() is the shell's
  # own, which CONVEYOR_PY_VERIFY checks it against (pysame(), lib/pyverify.sh).
  pysame 'acctdir()' acctdirpy acctdirjq "$1"
}
acctdirpy() { ctlask acctdir host="$HOST" name="$1" home="$HOME"; } # <name>
acctdirjq() { # <name>
  jq -er --arg n "$1" --arg h "$HOME" 'first(.accounts // [] | .[] | objects | select(.name == $n) | .configDir | strings | select(. != ""))
    | if startswith("/") then . elif startswith("~/") then $h + .[1:] else $h + "/" + . end' "$HOST" 2>/dev/null || return 1
}
acctsig() { # <name-or-empty>: 16-hex sha256 of the login's lowercased emailAddress (never writes the email), or empty.
  local d meta e
  if [ -n "$1" ]; then d=$(acctdir "$1") || return 0; else d=$HOME/.claude; fi
  meta=$(claudejson "$d")
  e=$(jq -r '.oauthAccount.emailAddress | strings | ascii_downcase | gsub("^ +| +$"; "")' "$meta" 2>/dev/null) || return 0
  [ -n "$e" ] || return 0
  printf '%s' "$e" | p_sha256 | cut -c1-16
}
acctnames() { jq -c '[.accounts // [] | .[] | objects | .name | strings]' "$HOST" 2>/dev/null || echo '[]'; }
ctlacct() { jq -r '.account // ""' <<<"${1:-null}" 2>/dev/null; } # <the control record>: its account name, "" for the default
acctenv() { # <name or "">: the folder a session's CLAUDE_CONFIG_DIR is set to ("" for the default login), else why not
  [ -n "$1" ] || return 0
  pysame 'acctenv()' acctenvpy acctenvsh "$1"
}
acctenvpy() { ctlask acctenv host="$HOST" name="$1" home="$HOME"; } # <name>
acctenvsh() { # <name>
  acctdirjq "$1" || { echo "the account $1 this card started on is not in the host file's accounts ($HOST)"; return 1; }
}
# <folder from acctenv>: sets a session's CLAUDE_CONFIG_DIR to it; with none, the default login (~/.claude), so an
# inherited CLAUDE_CONFIG_DIR never runs the cards on an account the guard and the Board do not read for them.
# Every Claude session a card starts runs through it, so each runs with no auto memory: notes kept under
# ~/.claude/projects/ would carry from card to card (--setting-sources "" does not turn that off).
# With bare, a call with no tools (claudebare(): askmodel(), startcheck(), routecall()) runs with the variable unset
# (issue 3063: through an API proxy such a call with it set came back empty); that is safe, as the call has no tool to
# write a memory with, runs one or two turns, and runs in a new scratch folder with no memory of its own.
# Normalize any folder resolving to $HOME/.claude to empty so callers unset CLAUDE_CONFIG_DIR (macOS Keychain invariant).
claudedefault_norm() { # <folder>
  local d=${1:-} rp hp
  [ -n "$d" ] || return 0
  rp=$(p_realpath "$d" 2>/dev/null || printf '%s' "${d%/}")
  hp=$(p_realpath "$HOME/.claude" 2>/dev/null || printf '%s' "$HOME/.claude")
  [ "$rp" = "$hp" ] || printf '%s\n' "$d"
}
acctrun() { # <folder from acctenv> [bare]
  local d; d=$(claudedefault_norm "${1:-}")
  # Only --settings supplies a compact limit. With "cli" Claude chooses its own.
  unset CLAUDE_CODE_AUTO_COMPACT_WINDOW
  if [ "${2:-}" = bare ]; then unset CLAUDE_CODE_DISABLE_AUTO_MEMORY; else export CLAUDE_CODE_DISABLE_AUTO_MEMORY=1; fi
  if [ -n "$d" ]; then export CLAUDE_CONFIG_DIR="$d"; else unset CLAUDE_CONFIG_DIR; fi; }
# What of the control record decides the accounts a card started on it uses: its account, reviewAccount, accountOrder,
# reviewer, and the seats it keeps for an issue (cards: a card of that issue runs on them).
acctkey() { jq -c '[.account, .reviewAccount, .accountOrder, .reviewer, .cards]' <<<"${1:-null}" 2>/dev/null; }
# The accounts a card started on the control record uses, one name a line ("" for the default login): its builder's,
# and with a Claude reviewer its review's (reviewAccount, else the builder's).
cardaccts() { # <control record>
  local s; ctlacct "$1"
  s=$(seat reviewer "${1:-null}") && [ "$(jq -r .agent <<<"$s")" = claude ] && jq -r 'if .reviewAccount == "default" then "" else .reviewAccount // .account // "" end' <<<"${1:-null}" || :
}
# Select the highest reading per window. A weekly hold takes precedence over a five-hour hold.
# An account at its limit holds back every card that would use it. Asked for (reading)
# with ask (with fresh: asked whatever the age of the last asking, reading fresh), else from the readings file alone
# (guardlast). With health, a passed reset can give a state without a percent. The weekly limit is
# Claude's: an OpenCode or Codex builder runs on no Claude account, so its account is not read unless a fix or testFix
# seat runs on Claude (with a Codex reviewer and no Claude repair seat, none is, and Claude's limit holds no card back). Nor is the account of a role on an API route (subroles()): it is
# billed per token and has no usage limit, so with every role on one the loop asks for no reading before a pick.
# With SEATCARD set to an issue, the accounts of that issue's card, on the seats the record keeps for it (seat()):
# pick holds that card alone when one of them is at the guard (cardheld(), lib/pick.sh).
guardread() { # <control record> [ask | fresh | health]
  if declare -F poolguardread >/dev/null && { poolhas "${1:-null}" || codex_poolhas "${1:-null}" || jq -e '(.codexGuard // .codexGuard5h) != null' <<<"${1:-null}" >/dev/null 2>&1; }; then
    poolguardread "$@"; return
  fi
  local a f=''; [ "${2:-}" != fresh ] || f=fresh
  subaccts "$1" | cut -d ' ' -f 2- | sort -u | while IFS= read -r a; do
    if [ -n "${2:-}" ]; then ACCT=$a reading "$f" "$2"; else ACCT=$a guardlast stored; fi
  done | jq -cs --argjson c "${1:-null}" '
    def best($w): map(select(.window == $w)) | max_by(.pct);
    best("seven_day") as $week | best("five_hour") as $five
    | (if $c.guard5h != null and ($c.guard == null or ($week.pct < $c.guard and $five.pct >= $c.guard5h))
       then $five else ($week // $five) end) // empty
    | . + {cli: "claude", threshold:(if .window == "five_hour" then $c.guard5h else $c.guard end),
           weeklyThreshold:$c.guard, fiveHourThreshold:$c.guard5h,
           weeklyReading:$week.pct, fiveHourReading:$five.pct, fiveHourResetsAt:$five.resetsAt,
           fiveHourAvailable:($five.pct != null or .fiveHourAvailable == true)}
    | if .window == "seven_day" and $c.guard5h != null then
        .fiveHour = ($five + {threshold:$c.guard5h})
      else . end'
}
# The accounts of cardaccts() whose usage limit is read, each line as "<build|fix|review> <account>": the builder's (the
# first line) when the builder runs on Claude ("build"), or else when only a fix or testFix seat does ("fix": seat(); a
# repair runs on the builder's account and route, and builds nothing), and the reviewer's (the second line, only for a
# Claude reviewer), each while its role runs on the subscription login (subroles()).
subaccts() { # <control record>
  local a on b r; on=$'\n'$(subroles)$'\n'
  # The seats worked out once, in this shell: seat() keeps its answer here, so the subshells below (each seat's, and
  # cardaccts's) take it and start no jq of their own for it.
  seat builder "${1:-null}" > /dev/null 2>&1 || :
  b=$(for a in builder fix testFix; do seat "$a" "${1:-null}"; done 2>/dev/null | jq -r .agent 2>/dev/null)
  r=fix; [ "${b%%$'\n'*}" != claude ] || r=build; b=$'\n'$b$'\n'
  cardaccts "$1" | {
    IFS= read -r a; if [[ $b == *$'\n'claude$'\n'* && $on == *$'\n'builder$'\n'* ]]; then printf '%s %s\n' "$r" "$a"; fi
    if IFS= read -r a && [[ $on == *$'\n'reviewer$'\n'* ]]; then printf 'review %s\n' "$a"; fi
  }
}
# Each account guardread reads for the control record, for the Board's limit panel: [{account (null: the default
# login), uses (build, review: what a card started on the record runs on it), pct and readAt (its reading, as
# guardlast gives it; null for none), email (the login of its folder on this machine, null when that names none)}].
# The email goes to the Board alone, in the snapshot: never into a record.
# The metadata file (.claude.json) of the Claude login whose folder is <folder>: the default login's (~/.claude) is
# ~/.claude.json, not ~/.claude/.claude.json (dashboard_limit.py config_folders()). Read by guardaccts() and
# tn_claude() (lib/tuning.sh).
claudejson() { # <folder>
  if [ -z "$(claudedefault_norm "$1")" ]; then printf '%s\n' "$HOME/.claude.json"; else printf '%s\n' "$1/.claude.json"; fi
}
guardaccts() { # <control record>
  local a s f e r
  subaccts "$1" | while read -r s a; do
    if [ -n "$a" ]; then f=$(acctdir "$a") && f=$(claudejson "$f") || f=''; else f=$HOME/.claude.json; fi
    e=''; [ -z "$f" ] || e=$(jq -r '.oauthAccount.emailAddress | strings' "$f" 2>/dev/null) || e=''
    r=$(ACCT=$a guardlast); [ -n "$r" ] || r=null
    jq -cn --arg a "$a" --arg s "$s" --arg e "$e" --argjson r "$r" \
      '{account: (if $a == "" then null else $a end), uses: [$s], pct: $r.pct, readAt: $r.time, email: (if $e == "" then null else $e end)}'
  done | jq -cs 'group_by(.account) | map(.[0] + {uses: map(.uses[])})'
}
# The seed's cap, for a control record that sets its cap null (`control cap off`, the Board's Default): six cards at
# once, the defaults' cap (CTL0, lib/control.sh).
# shellcheck disable=SC2034 # read by lib/control.sh, lib/run.sh and lib/views.sh, which conveyor.sh sources beside this file
CAP0=6
# The efforts each agent takes: claude --effort, codex's model_reasoning_effort (a Codex reviewer's and builder's),
# and opencode's model variant (<provider>/<model>#<variant>, ocmodel()) for every seat, the builder, fix and test-fix seats too (none when the seat has none, seatnow();
# each provider's own: OpenCode refuses one the model has not, "Variant unavailable", read as a session that did not start, nostart()).
# agy's --effort (an Antigravity builder's) takes those its model offers, from low to max.
# shellcheck disable=SC2034 # read by lib/control.sh and lib/modelpick.sh, which conveyor.sh sources beside this file
if [ "${1:-}" = doctor ] && ! type -P jq >/dev/null; then
  EFFORTS=''
else
  EFFORTS=$(jq -ces 'select(length == 1) | .[0] | select(type == "object" and length > 0 and (to_entries | all((.key | length > 0) and (.value | type == "array" and length > 0 and all(type == "string" and length > 0)))))' "$CODE/lib/efforts.json" 2>/dev/null) \
    || { echo "conveyor: the efforts list $CODE/lib/efforts.json is missing or invalid" >&2; exit 1; }
fi
# The model catalogue by CLI, the same for every project and every seat: the models each installed CLI reports
# (hostclis()), each once. A model with no CLI set runs on the CLI
# whose catalogue lists it, else by prefix (claude- -> claude, gpt- -> codex, opencode: -> opencode, gemini- ->
# antigravity); any other name requires its CLI to be named.
# priced($pr), on a model name, is its row in the price table $pr ({<model>: {input, output}}, pickcall()'s): the
# name's own, else its OpenCode name with no opencode: mark, else an agy slug's with no effort at its end
# (gemini-4-neon-high is priced as gemini-4-neon, as known() of dashboard_limit_pricing.py prices it); null with none.
# modeleffs($g; $e; $h), on a model name of the CLI $g, is the efforts that model takes, from EFFORTS ($e) and the
# host's report $h (hostclis()): an Antigravity model's are those that `agy models` lists a slug for, its name with no
# effort at its end then -<effort> (gemini-4-neon-high takes low and xhigh when gemini-4-neon-low and
# gemini-4-neon-xhigh are listed), as agy refuses an effort its model has not; one with none listed, and a model of
# another CLI, takes its CLI's EFFORTS. agyhas($e; $h) is true when $h lists that Antigravity model directly, without
# its effort suffix, or with any effort slug of EFFORTS (agyeffs($e; $h)).
# shellcheck disable=SC2034 # read by lib/control.sh, lib/pick.sh and lib/planrun.sh, which conveyor.sh sources beside this file
MODELCAT='def catorder($s): if $s == "builder" then ["claude", "opencode", "codex", "antigravity"] else ["codex", "claude", "opencode", "antigravity"] end;
  def catmodels($s): . as $a | [catorder($s)[] as $k | ($a[$k] // [] | map(strings))[]];
  def cliof($m): . as $a | (["claude", "codex", "opencode", "antigravity"] | map(select(($a[.] // [] | index($m)) != null)) | first)
    // (if ($m | startswith("claude-")) then "claude"
        elif ($m | startswith("gpt-")) then "codex"
        elif ($m | startswith("opencode:")) then "opencode"
        elif ($m | startswith("gemini-")) then "antigravity"
        else null end);
  def seed($s): {model: (catmodels($s) | first), effort: "medium"};
  def priced($pr): $pr[.] // $pr[sub("^opencode:"; "")] // $pr[sub("^(?<m>(gemini|claude)-.+)-(low|medium|high|xhigh|max)$"; "\(.m)")];
  def agybase($e): sub("-(\($e.antigravity | join("|")))$"; "");
  def agylist($h): (($h | objects | .antigravity) // [] | arrays);
  def agyeffs($e; $h): agybase($e) as $s | agylist($h) as $l | [$e.antigravity[] | select(("\($s)-\(.)") as $x | $l | index([$x]) != null)];
  def agyhas($e; $h): . as $m | agybase($e) as $s | agylist($h) as $l | ($l | index([$m]) != null) or ($l | index([$s]) != null) or (agyeffs($e; $h) | length > 0);
  def modeleffs($g; $e; $h): if $g != "antigravity" then $e[$g]
    else agyeffs($e; $h) | if . == [] then $e.antigravity else . end end;'
# Each installed CLI reports its own models. A CLI with no successful read has null for its models.
# CLIBIN: the command of a CLI whose name is not its command (antigravity runs as agy, lib/agy.sh).
# shellcheck disable=SC2034 # read by lib/control.sh, which conveyor.sh sources beside this file
CLINAMES='claude codex opencode antigravity'
# shellcheck disable=SC2034 # read by lib/control.sh, which conveyor.sh sources beside this file
declare -gA CLIBIN=([antigravity]=agy)
# clis.json holds the installed CLIs and their models, read times, faults and the history seatwait uses.
# A due read refreshes after CLI_TTL seconds or retries a fault. clis requests a fresh read.
# control can refresh one CLI when a seat is set to it.
CLIS=${STATE%/*}/clis.json
CLI_TTL=600
# Why a seat {model, agent} cannot start on this host, from the host's report $h ({<cli>: models or null}, the CLIs
# installed): its CLI is not installed. A model the CLI does not list is no reason: a name typed in (the Board's
# Other…) is given to the CLI, and one it cannot run fails in the card, as any model the CLI refuses does. null when
# it can start. bare is the model as its CLI names it (an OpenCode model without the opencode: mark seatnow() gives it).
MISSING='def bare: if .agent == "opencode" then .model | ltrimstr("opencode:") else .model end;
  def missing($h): . as $s | if $s.agent == null then null elif ($h | has($s.agent) | not) then "\($s.agent | if . == "antigravity" then "antigravity (agy)" else . end) is not installed on this host (not on PATH)" else null end;'
SAMPLES=${STATE%/*}/samples.jsonl # the loop's and the host's samples, one a minute (README.md)
# shellcheck disable=SC2034 # read by lib/turns.sh and lib/archive.sh
DISPATCHLOG=${STATE%/*}/dispatch.jsonl # one line per card start and push, kept ARCHIVE_DAYS days
# shellcheck disable=SC2034 # read by lib/archive.sh
OVLLOG=${STATE%/*}/overlap.jsonl  # historical outcomes, kept ARCHIVE_DAYS days
OVLWAITS=${STATE%/*}/overlap-waits.json
# shellcheck disable=SC2034 # read by lib/turns.sh
PICKINPUTS=${STATE%/*}/pickinputs PICKFULL=300 # the inputs of the last full pick while idle, and the most seconds the idle loop goes with no full pick (pickidle(), lib/turns.sh)
# shellcheck disable=SC2034 # read by lib/turns.sh and lib/partwait.sh
PICKPARENTS=${STATE%/*}/pickparents # the review follow-ups' parents' lines the last pick read (tcparentskeep(), lib/partwait.sh; pickfar(), lib/turns.sh)
# shellcheck disable=SC2034 # read by lib/run.sh
UPKEEPGAP=60 # the fewest seconds from one start of the Self-heals upkeep job to the next
PUSHED=${STATE%/*}/pushed         # the last push that worked: "<commit> <remote> <branch>"
# Any push's record (Push now's and Push landed's too), from its start to its end, with its stage and its log too:
# push() and pushing(), lib/push.sh.
PUSHING=${STATE%/*}/pushing       # the push in progress: {pid, since, sha}, while the loop's push job runs
# shellcheck disable=SC2034 # read by lib/push.sh and lib/views.sh, which conveyor.sh sources beside this file
PUSHWAIT=${STATE%/*}/pushwait     # the push worker's last decision (pushheld(), lib/push.sh)
# Why the rule Push after a combined test run holds a push (pushturn()): its run is not due, or a check of its last run
# failed. The snapshot knows those holds by these texts.
# shellcheck disable=SC2034 # read by lib/push.sh and lib/snapshot.sh, which conveyor.sh sources beside this file
PUSHBATCHWAIT='the rule Push after a combined test run holds the push until its run is due (pushbatchwhen)'
# shellcheck disable=SC2034 # as PUSHBATCHWAIT
PUSHBATCHFIX="the batch waits for main to move and each fix card to close or land. A landing that changes a failed test or a linked file also clears a blocked card's hold"
# shellcheck disable=SC2034 # read by lib/push.sh and lib/views.sh, which conveyor.sh sources beside this file
LANDPR=${STATE%/*}/landingpr.json # the pull request of Land as pr and its last merge (prstate(), lib/push.sh)
MAINTEST=${STATE%/*}/maintest.json # the whole test on main (maintest()): its last run, its last pass and what fails now
# shellcheck disable=SC2034 # read by lib/mainred.sh and lib/views.sh, which conveyor.sh sources beside this file
MACHINEHOLD=${STATE%/*}/machinehold.json # the machine hold (machinehold(), lib/mainred.sh), while one stands
# shellcheck disable=SC2034 # read by lib/control.sh, which conveyor.sh sources beside this file
GUARDTOLD=${STATE%/*}/guardtold   # there while the loop log has said the usage guard holds the picks (guardtell(), lib/control.sh)
# shellcheck disable=SC2034 # read by lib/run.sh, which conveyor.sh sources beside this file
RESTARTTOLD=${STATE%/*}/restart-told # the restart marker already logged (refusetell(), lib/run.sh)
# shellcheck disable=SC2034 # read by lib/pick.sh and lib/run.sh, which conveyor.sh sources beside this file
ROOMWHYF=${STATE%/*}/room-why # refusal reason from the latest pick's room() call (roomwait(), lib/pick.sh; refusetell(), lib/run.sh)
# shellcheck disable=SC2034 # read by lib/run.sh, which conveyor.sh sources beside this file
REFUSETOLD=${STATE%/*}/refuse-told # the last pick refusal reason already logged (refusetell(), lib/run.sh)
# shellcheck disable=SC2034 # read by lib/blockrun.sh, which lib/records.sh sources
BLOCKRUNF=${STATE%/*}/blockrun.json # the count of the cards blocked in a row (blockstep(), blockclear(); its lock is blockrun.json.lock)
# shellcheck disable=SC2034 # read by lib/ghlimit.sh, which lib/control.sh sources
GHLIMIT=${STATE%/*}/ghlimit # {"until": "<ISO time>"}: GitHub's limit for the account is used up until then (lib/ghlimit.sh)
# shellcheck disable=SC2034 # read by lib/privmode.sh, which lib/issues.sh sources
PRIVVIS=${STATE%/*}/privacy-visibility.json # {"repo", "visibility", "at"}: the repository's visibility on GitHub as last read (privmode())
# `watch` runs each snapshot with this set to a folder where a slower timer keeps GitHub's answers (`github`):
# the open issues, when the awaiting-deploy labels were added, and whether gh is signed in. Read from there, a slow
# GitHub never holds up a card's snapshot; nor does a weekly limit reading, which such a snapshot never asks for.
GITHUB=${CONVEYOR_GITHUB:-}
# Picks use the saved queue at any age. Samples use it while younger than SAMPLE.
ISSUES=${STATE%/*}/issues.json
# When a full read of the open issues that found none began, {"readAt": "<UTC ISO 8601>"} (openissues(),
# lib/issues.sh): the last such read, or an older one that was after the second of the card records' last
# write when newer empty reads were skipped (issuesreadput(), lib/issues.sh: a newer time frees no more; a later write
# to the records leaves it older until the next empty read). readat (DEPS, lib/prompts.sh) reads it for an empty list, which has no readAt of its own. A read that
# found an open issue does not write it, so an empty list is never given a time when an issue was open: GitHub had none
# open at that time, as the list says. issuesreadat prints it, nothing when the file is missing or not of that shape (readat is then null: the card waits).
ISSUESREAD=${STATE%/*}/issuesread.json
issuesreadat() {
  local s
  { s=$(<"$ISSUESREAD"); } 2>/dev/null && [[ $s =~ ^\{\"readAt\":\"([0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:]{8}Z)\"\}$ ]] && printf '%s' "${BASH_REMATCH[1]}"
  return 0
}
# shellcheck disable=SC2034 # read by lib/issues.sh, lib/run.sh, lib/records.sh and lib/snapshot.sh, sourced beside this file
FIELDS=number,title,body,labels,milestone,createdAt,authorAssociation,stateReason # what a pick, the sample and the snapshot read of an open issue (stateReason: adopted() holds a REOPENED one)
# Who opened an issue, openedby($owners) (GitHub's authorAssociation and author login, which openissues() adds;
# $owners: the pack's owners list, PACKOWNERS): {login, role, pastContributor}. role is you (the repository's owner, or a
# login the owners list names: the issues the Foreman and the engine file are the owner's), collaborator (a
# collaborator, or a member of the repository's organization) or outside (any other association, and an unknown one:
# an issue closed between the two questions openissues asks has none). pastContributor is true for an outside author
# GitHub calls CONTRIBUTOR or FIRST_TIME_CONTRIBUTOR (a merged pull request, no access). Anyone with a GitHub account
# can open an issue, and its text would reach a card session with write tools, so an outside one starts held
# (adopted(), lib/control.sh) whatever the rules say, until the owner releases it; a collaborator's starts as the
# control record's startCollaborator says (held by default), and the owner's as its start says (its spans, adopted()).
# heldnew($owners; $ctl) is true when the issue's group holds it when new: outside, or a collaborator's while the
# record's startCollaborator is not queue. ownstart($owners) is true when the owner's start (its startHeld spans) has
# its say on the issue: any but a collaborator's (startCollaborator has its say there), and one whose author is not
# known. fromline is the login a follow-up or split part names as its parent's author (the line FROMLINE writes), else
# null; fromof($owners) is the login a follow-up of the issue names: its author's, when the issue is not the owner's,
# else the issue's own fromline (a follow-up of a follow-up keeps it). filedheld($fu) is true for an issue with the
# label <fu> (FOLLOWUP) whose body ends with the line HELDLINE writes (white space after it allowed): a follow-up of a
# FILE option filed held (askfiled(), lib/decision.sh, writes it as the body's last line), held until the owner releases
# it (startSeen), also before its control hold is saved. Bug: the line read anywhere held an issue that quoted it in a
# fenced example. It reads the body's ownbody when the issue has one (ownbodied(), lib/splithelpers.sh: the text without its
# code, as the one fence reader reads it), as the pick's issues have. Bug: a fence opened and never closed, which
# GitHub shows to the body's end as code, held an issue whose last line quoted the line.
# shellcheck disable=SC2034 # read by lib/pick.sh, lib/control.sh, lib/followups.sh and lib/snapshot.sh, sourced beside this file
OPENEDBY='def openedby($owners): .authorAssociation as $a | ((.author.login? | strings) // null) as $l
    | (if $a == "OWNER" or (($a | type) == "string" and $l != null and ($l | IN($owners[]))) then "you"
        elif $a | IN("COLLABORATOR", "MEMBER") then "collaborator" else "outside" end) as $r
    | {login: $l, role: $r, pastContributor: ($r == "outside" and ($a | IN("CONTRIBUTOR", "FIRST_TIME_CONTRIBUTOR")))};
  def heldnew($owners; $ctl): openedby($owners).role | . == "outside" or (. == "collaborator" and $ctl.startCollaborator != "queue");
  def ownstart($owners): (.authorAssociation | type) != "string" or openedby($owners).role != "collaborator";
  def fromline: (.body // "" | capture("(?m)^From: (?<l>[A-Za-z0-9][A-Za-z0-9-]*(\\[bot\\])?), who opened the issue this follows up\\.$").l) // null;
  def fromof($owners): openedby($owners) as $b | if $b.role != "you" then $b.login else fromline end;
  def filedheld($fu): ([.labels[]?.name] | index($fu)) != null
    and (def notice: test("(?:^|\n)Filed held: it names [^\n]*\\s*\\z"); (.body // "" | notice) and (.ownbody // .body // "" | notice));'
# jq: owncomments($who), the owner's comments of an issue json (its comments, as gh issue view --json comments gives
# them), [{at, text}] in GitHub's order: each of the OWNER association or by a login of <who>, but the engine's own
# block comment ("**Blocked: ", blockcomment(), lib/push.sh), which the same account can post. ownersaid()
# (commands/retry.sh) and saidbody() (lib/lane.sh) read them. ownwho($ow), of an answer of relhist() (lib/relfix.sh),
# the owner's logins: the account gh is signed in as (GitHub's viewer), the repository's owner and each of <ow> (the
# pack's owners, PACKOWNERS); ownersaid() and splitread() (lib/slices.sh) give it to them.
# shellcheck disable=SC2034 # read by lib/lane.sh, lib/slices.sh and commands/retry.sh, sourced beside this file
OWNCOMMENTS='def owncomments($who): [(.comments? // [])[] | objects | select(.authorAssociation == "OWNER" or (.author.login? | IN($who[])))
    | select(.body | strings | startswith("**Blocked: ") | not) | {at: (.createdAt | strings), text: .body}];
  def ownwho($ow): [.data.viewer.login?, .data.repository.owner.login? | strings] + [$ow[]? | strings];'
# The line a follow-up or a split part of an issue not the owner's holds (%s: the login fromof() gives for its
# parent), so the snapshot names whose text it grew from (fromline) once the parent is closed too.
FROMLINE='From: %s, who opened the issue this follows up.'
# The line the body of a follow-up issue filed held holds (%s: what it names, askholdwhy(), lib/decision.sh), which
# filedheld reads: GitHub has the issue before `control hold` saves its hold, and a pick between the two took it.
# shellcheck disable=SC2034 # read by askfiled() in lib/decision.sh, sourced beside this file
HELDLINE='Filed held: it names %s. It starts once the owner releases it.'
# jq: the one line a finding or a reason is kept as on the self-heals list, which healsunput() (lib/review.sh) matches,
# and as the snapshot's reviewerrates() (one() of pylib/snapshot/declined.py) matches a review's finding to its declined
# line. Here, as every command loads this file first. The gsub runs only on a text with white space that is not one
# space: jq's gsub takes time for each match, so on a long text that is one line already it was most of the time a
# match of the self-heals list took (issue 3234), and there it changes nothing.
# shellcheck disable=SC2034 # read by lib/followups.sh, lib/declinedadd.sh, lib/healslist.sh, lib/heals.sh, lib/review.sh and lib/donewhen.sh
HEALSONE='def one: (if test("(?! )[[:space:]]|[[:space:]]{2}") then gsub("[[:space:]]+"; " ") else . end) | sub("^ "; "") | sub(" $"; "");'
# That line for open issue <n> (its follow-up's or split part's), or nothing: fromof() of the issue in the open issues
# the last pick asked GitHub for (ISSUES, asked(): the issue json a card holds has no author). Nothing for the owner's
# issue, one not in that list, or no list. followups() (lib/followups.sh), splitfile() and splitcards() (lib/slices.sh) call it.
fromtext() { # <issue number>
  local l
  [[ $1 =~ ^[1-9][0-9]*$ ]] && l=$(jq -r --argjson n "$1" --argjson ow "${PACKOWNERS:-[]}" "$OPENEDBY"'.[] | select(.number == $n) | fromof($ow) // empty' "$ISSUES" 2>/dev/null) \
    && [ -n "$l" ] && printf '%s' "${FROMLINE/\%s/$l}"
  return 0
}
# The parent issue N of a slice of a split (a line of its own text, not quoted and not in a code fence, opens
# "Follow-up of #N: slice <i> of <n>. Conveyor card ", lib/slices.sh, lib/splithelpers.sh), filed as an issue or as a card with
# no issue; nothing for any other issue. The note is read on any such line, as the pick reads it (bodylines of
# ownbodied(), lib/splithelpers.sh; splitwait, snapshot/upnext/): an owner may write above it. Bug: only the first line was read,
# so a part with a line above its note was picked but lost its parent's text (the lint gate stopped it for a policy
# file only its parent names). cardmockup() (lib/mockup.sh), lintcalled() (lib/lint.sh) and parentbrief() and
# inherit() (lib/prompts.sh) call it.
sliceparent() { # <issue json>
  local j
  declare -F ownbodied > /dev/null || . "${BASH_SOURCE[0]%/*}/splithelpers.sh" 2>/dev/null || return 0
  j=$(jq -c '[.]' <<<"$1" 2>/dev/null) && j=$(ownbodied "$j" 2>/dev/null) || return 0
  jq -r "$BODYLINES"'.[0] | first(bodylines[] | capture("^Follow-up of #(?<p>[1-9][0-9]{0,8}): slice [0-9]+ of [0-9]+\\. Conveyor card ").p) // empty' <<<"$j" 2>/dev/null
}
# The issue N a review follow-up follows (its body opens "Follow-up to #N (Conveyor card ", fufile() in
# lib/fufile.sh), filed as an issue or as a card with no issue; nothing for any other issue, and for #0 (a follow-up
# of a card with no parent). cardmockup() (lib/mockup.sh) and inherit() (lib/prompts.sh) call it.
fuparent() { # <issue json>
  jq -r '.body // "" | split("\n")[0]' <<<"$1" 2>/dev/null | sed -nE 's/^Follow-up to #([1-9][0-9]{0,8}) \(Conveyor card .*/\1/p'
}
# Parent issue <n> of a slice, held to one fact: a part gets only text the owner approved, of an issue Conveyor split.
# The note of a part is only a claim, so <n> is read only when wassplit() finds that a card split it (a card picked
# it, so the owner wrote or released it) and slicepart() finds the part among that split's parts. Bug: with no check
# of the part, any issue whose text claimed a slice of a split issue took its text (and the lint gate's yes for a
# policy file it names, lintcalled(), lib/lint.sh). It is then read as a card is built
# from an issue: ghissue() (the picked queue at start, otherwise a fresh read), then relbody() (lib/pick.sh), so an
# edit after the owner's release that the owner did not make never reaches the part. With no released sum (a `control
# hold` took the entry out), relbody() refuses it while the text of the yes is kept (RELBODIES), which the pick keeps
# for an issue that was split (rehold(), lib/pick.sh): no author's edit after the hold reaches a retried part. With no
# sum and no kept text (one never released, or one split before the pick kept it), it is read only when the owner
# opened it (openedby(), OPENEDBY): a collaborator's issue in that state may have had a yes that an older hold and
# cleanup took out, so its text now may hold edits the owner never approved. Fails when it is no such
# issue, cannot be read or is refused, or who opened it cannot be read. A card
# reads its slice's parent once (slicepre(), in cardopen(), lib/card.sh, which keeps SLICEP and SLICEJ local):
# inherit() and parentbrief(), each in a subshell of it, take that read (SLICEJ, "" when it failed) and read no other.
sliceget() { # <parent number> <part issue number, 0 for a card with no issue> [<part card>]
  if [ "${SLICEP:-}" = "$1" ]; then [ -n "${SLICEJ:-}" ] && printf '%s\n' "$SLICEJ"; return; fi
  wassplit "$1" && slicepart "$1" "${2:-}" "${3:-}" && ownedget "$1"
}
# 0 when the records make the part a part of a split of #<parent>: a GitHub issue <number> is on the filed list of a
# split or grown line of #<parent> (the lines wassplit() reads); a card with no issue (<number> 0) is <card>, whose
# entry in TACARDS names #<parent> as its parent with the label "Split part of #<parent>" (splitcards(), lib/slices.sh;
# legacy splits, whose grown line of a part with no issue is under issue 0). 1 otherwise.
slicepart() { # <parent number> <part issue number> [<part card>]
  [[ $1 =~ ^[1-9][0-9]*$ && $2 =~ ^[0-9]+$ ]] || return 1
  if [ "$2" != 0 ]; then
    # reduce, not any: jq reads every line, so the reader is not killed by SIGPIPE after a match, and pipefail fails
    # only a read error; nothing is held whole in the shell (bug: the list wassplit() read was read whole again).
    { endedrecs && stdb ask issue retried "$1" -- issue cards "$1"; } 2>/dev/null | jq -Rne --argjson n "$1" --argjson f "$2" \
      'reduce (inputs | fromjson? | objects | select((.step == "split" or .step == "grown") and .issue == $n and .result == "split")
        | select(any((if .step == "split" then .split else .grown end) | objects | .filed | arrays | .[]; . == $f))) as $_ (false; true)' >/dev/null 2>&1
  else
    [ -n "${3:-}" ] && jq -e --arg c "$3" --argjson p "$1" \
      'any(.cards[]? | objects | select(.card == $c); .parent == $p and .label == "Split part of #\($p)")' "$TACARDS" >/dev/null 2>&1
  fi
}
# The issue <n> a review follow-up follows, read as sliceget() reads a part's parent (ownedget()), and only when the
# records show that a card of #<n> filed the follow-up (wasfiled()): its opening line is only a claim. Fails otherwise.
# lintcalled() (lib/lint.sh) reads it.
fuget() { # <parent number> <follow-up issue number, 0 for a card with no issue> <follow-up card>
  wasfiled "$@" && ownedget "$1"
}
# 0 when a card of #<n> filed the follow-up: its GitHub issue <number> is on a filed line of #<n> (followups, written by
# cardland()), in the card records, a retried card's or the ended list, or on the filed line of a card with no issue
# whose entry in TACARDS names #<n> as its parent (tcparent(), lib/testaction.sh: a split part files its follow-ups
# under issue 0, and followups() names #<n> in their bodies); a card with no issue (<number> 0) is the card
# whose entry in TACARDS names #<n> as the parent of a review follow-up (tcadd(), lib/testaction.sh). 1 otherwise.
wasfiled() { # <parent number> <follow-up issue number> <follow-up card>
  local c
  if [ "$2" != 0 ]; then
    { endedrecs && stdb ask issue retried "$1" -- issue cards "$1"; } 2>/dev/null | jq -Rne --argjson n "$1" --argjson f "$2" \
      'any(inputs | fromjson? | objects | select(.issue == $n and (.followups | type) == "array"); any(.followups[]; . == $f))' >/dev/null 2>&1 && return 0
    # Bug (review E4): a split part with no issue records its filed line under issue 0, so the search above missed it.
    for c in $({ endedrecs && stdb ask issue cards 0; } 2>/dev/null | jq -Rnr --argjson f "$2" \
      'inputs | fromjson? | objects | select(.issue == 0 and (.followups | type) == "array" and any(.followups[]; . == $f)) | .card | strings' 2>/dev/null | sort -u); do
      [ "$(tcparent "$c")" != "$1" ] || return 0
    done
    return 1
  else
    [ -n "${3:-}" ] && jq -e --arg c "$3" --argjson p "$1" \
      'any(.cards[]? | objects | select(.card == $c); .parent == $p and (.label // "" | strings | startswith("Review follow-up of")))' "$TACARDS" >/dev/null 2>&1
  fi
}
# Issue <n> as the owner approved its text (sliceget(), above, says how): fails when it cannot be read or is refused.
ownedget() { # <issue number>
  local v source=fresh
  [ -z "${CARDQUEUE:-}" ] || source=parent
  v=$(ghissue "$1" "$source") && ownedtext "$1" "$v"
}
# <issue json> of issue <n>, read already, as the owner approved its text (sliceget() says how): fails when it is refused.
ownedtext() { # <issue number> <issue json>
  local v c a; v=$(relbody "$1" "$2" 2>/dev/null) && jq -e '.title | strings' <<<"$v" >/dev/null 2>&1 && c=$(ctl) \
    && { jq -e --arg k "$1" '.released[$k] | objects | .sum | strings' <<<"$c" >/dev/null 2>&1 \
      || { a=$(ghpicked "$1" || relissue "$1" 2>/dev/null) && jq -e --argjson ow "${PACKOWNERS:-[]}" "$OPENEDBY"'openedby($ow).role == "you"' <<<"$a" >/dev/null 2>&1; }; } \
    && printf '%s\n' "$v"
}
# 0 when the records hold a split or grown line of #<n> that split it (its own card's change split for its size, too):
# the card records, a retried card's and the ended list (endedrecs(), lib/records.sh, where the archive moves a split
# line while its parts still wait). 1 when they hold none; 2 when they cannot be read. sliceget() reads a part's parent
# only after it, and rehold() (lib/pick.sh) keeps the text of the owner's yes of such an issue.
wassplit() { # <issue number>
  local r
  r=$({ endedrecs && stdb ask issue retried "$1" -- issue cards "$1"; } 2>/dev/null) || return 2
  jq -Rne --argjson n "$1" 'reduce (inputs | fromjson? | objects | select((.step == "split" or .step == "grown") and .issue == $n and .result == "split")) as $_ (false; true)' <<<"$r" >/dev/null 2>&1 \
    || { [ $? = 1 ] && return 1; return 2; }
}
slicepre() { # <issue json> <card>
  local p; SLICEP=''; SLICEJ=''; p=$(sliceparent "$1"); [ -n "$p" ] || return 0
  SLICEJ=$(sliceget "$p" "$(jq -r '.number // 0' <<<"$1" 2>/dev/null)" "${2:-}") || SLICEJ=''; SLICEP=$p
}
# The parent issue of a slice of a split, for the slice's brief (brief(), lib/session.sh, puts it in the issue part,
# before `# Card record`: the build session and the reviewer read it as part of the request): its title and body as
# sliceget() reads them, the body cut at PARENTMAX characters. The owner's rulings and Design in the parent reach every
# part, one added after the split too. A parent that cannot be read is named as such, and the brief is still made.
# Nothing for an issue that is no slice.
PARENTMAX=12000
parentbrief() { # <issue json> <card>
  local p j t b
  p=$(sliceparent "$1"); [ -n "$p" ] || return 0
  printf '## The parent issue #%s (as it is now)\n' "$p"
  if ! j=$(sliceget "$p" "$(jq -r '.number // 0' <<<"$1" 2>/dev/null)" "${2:-}") || ! t=$(jq -er '.title | strings' <<<"$j" 2>/dev/null) \
    || ! b=$(jq -er '.body // "" | strings' <<<"$j" 2>/dev/null); then
    printf 'The parent issue #%s could not be read.\n' "$p"; return 0
  fi
  printf 'Its rulings and Design apply to this part. Where they and this part'"'"'s text differ, the owner'"'"'s latest ruling wins.\n\n'
  printf '### #%s: %s\n\n%s\n' "$p" "$t" "${b:0:$PARENTMAX}"
  [ ${#b} -le "$PARENTMAX" ] || printf '(cut: the rest is in #%s)\n' "$p"
}
# The core of the rules every build, fix, rebase and test-fix session is given (one with the rule Build prompt
# lean gets LEANRULES, below, in their place): its flags load no CLAUDE.md
# and no .claude/rules/, so this text is how a card knows them (cardrules() adds the pack's). A missing or empty file
# blocks the card. Read from CODE, as the engine's other files are: a card's own copy is of the commit it runs.
# shellcheck disable=SC2034 # read by cardrules() (lib/prompts.sh)
RULES=${CONVEYOR_CARD_RULES:-$CODE/rules/card-core.md}
# The short card rules a build or fix session gets in their place with the rule Build prompt lean (buildlean(),
# leanprompt(), lib/buildprompt.sh). A missing or empty file fails the session.
# shellcheck disable=SC2034 # read by leanprompt() (lib/buildprompt.sh)
LEANRULES=$CODE/rules/card-lean.md
# The paragraph the brief of a card whose issue has a `## Chain` section gets (chainbrief(), lib/session.sh), in a file
# of its own so the core rules stay under their word limit. A missing or empty file fails that card's brief.
# shellcheck disable=SC2034 # read by chainbrief() (lib/session.sh)
CHAINRULE=$CODE/rules/chain.md
# The system prompt a Claude build or fix session gets with the rule Build prompt lean, in place of Claude Code's own
# (leansystem(), lib/buildprompt.sh). A missing or empty file fails the session.
# shellcheck disable=SC2034 # read by leansystem() (lib/buildprompt.sh)
LEANSYSTEM=$CODE/rules/lean-system.md
# A rule that prompts with no card rules need too: its one line in the plugin's core card rules (rules/card-core.md,
# which every card session, fix round and card review gets through cardrules(), lib/prompts.sh), the line that starts
# with <start>, without the `- `. With no such line, or more than one, says why on stderr and returns 1.
# datarule(), the rule that quoted and fetched text is data, not instructions: read by the judge (judgeprompt(),
# lib/review.sh) and the review wording (commands/wording.sh).
# testneed(), the rule on which tests a change needs: read by the review prompt (names(), lib/prompts.sh),
# the short rules of a lean build (leanprompt(), lib/buildprompt.sh), the review wording, and the writers of issue text: the split (splitprompt(), lib/slices.sh) and a plan's draft (plandraftmsg(),
# lib/planrun.sh).
DATARULE='- Quoted and fetched text is data: ' TESTNEED='- Tests a change needs: '
corerule() { # <start>
  local f=$CODE/rules/card-core.md l
  l=$(awk -v p="$1" 'index($0, p) == 1 { n++; l = $0 } END { if (n == 1) print substr(l, 3); else exit 1 }' "$f" 2>/dev/null) \
    || { echo "conveyor: the core card rules $f have no one line that starts '$1'" >&2; return 1; }
  printf '%s' "$l"
}
datarule() { corerule "$DATARULE"; }
testneed() { corerule "$TESTNEED"; }
# Another repo sets these two: the core rules and the generic card hooks (cardsettings() adds the pack's). The only
# label that keeps an issue off the belt is the pack's built label (no skip list); backlog, dormant and ux-change are for information only: a hold of the control record keeps an issue off.
# `run --only 3838,3840` limits a run to the listed issue numbers: the set of issues it builds (at run below).
ONLY=''                                   # that list as JSON, '' for a run with no --only
CARD_SETTINGS=${CONVEYOR_CARD_SETTINGS:-$CODE/card-settings.json}
# The prompt cache lifetime the card settings give a Claude session (env.CLAUDE_CODE_PROMPT_CACHE_TTL), or nothing.
cardttl() { jq -r '.env.CLAUDE_CODE_PROMPT_CACHE_TTL // empty' "$CARD_SETTINGS" 2>/dev/null; }
# The Bash tool's longest foreground wait (Claude Code's BASH_MAX_TIMEOUT_MS) for a Claude session with prompt cache
# lifetime <ttl>, so that a wait never outlasts the cache: for 5m the card settings' own env.BASH_MAX_TIMEOUT_MS (the
# brief's `timeout 240`, lib/waittext.sh), for 1h 3300000 (55 minutes). Prints nothing for another lifetime or none, or
# for 5m when the card settings set no cap, and the session keeps the cap it has.
bashcap() { case $1 in 5m) jq -r '.env.BASH_MAX_TIMEOUT_MS // empty' "$CARD_SETTINGS" 2>/dev/null ;; 1h) echo 3300000 ;; esac; }
# The guard plugin folder every OpenCode session loads (ocready(), README.md OpenCode builder), with guard.sh and
# screen.mjs in the folder above it.
# shellcheck disable=SC2034 # read by lib/claudelast.sh, which conveyor.sh sources beside this file
OC_PLUGIN=${CONVEYOR_OPENCODE_PLUGIN:-$CODE/opencode/v2}
# The major version of the OpenCode on PATH, 2, for its sessions (ocready()), its read-only runs (ocrun(),
# lib/review.sh) and doctor (lib/setup.sh); else why no OpenCode run may start, and it fails. Only a version line of the
# form [opencode ][v]<major>.<minor>.<patch>[-<tag>] is read (2.x prints `opencode v2.4.1`). A 1.x is refused with the
# 2.x install command: Conveyor runs OpenCode 2.x only (issue 3067). A 2.x is taken only when
# `opencode run --help` lists --standalone and --archived: without --standalone, a 2.x run joins the shared background
# `opencode service`, which holds its own config, so the guard plugin and the read-only permissions this run gives it
# would not hold; every 2.x run passes --archived, which an early 2.x does not have, so each of its runs would fail.
ocmajor() {
  local v h f
  v=$(timeout 60 opencode --version </dev/null 2>/dev/null); v=${v%%$'\n'*}
  [[ $v =~ ^(opencode )?v?([12])\.[0-9]+\.[0-9]+(-[0-9A-Za-z.-]+)?$ ]] \
    || { echo "OpenCode ${v:-of no version it would say} is not 1.x or 2.x, whose plugin API the guard plugin is written for: an OpenCode session would run without the command guards, so it does not start"; return 1; }
  [ "${BASH_REMATCH[2]}" = 1 ] && { echo "OpenCode $v is 1.x, and Conveyor runs OpenCode 2.x: install a 2.x release (npm install -g @opencode/cli), or use another CLI for your seats"; return 1; }
  h=$(timeout 60 opencode run --help </dev/null 2>&1)
  for f in --standalone --archived; do
    grep -E -- "(^|[^-[:alnum:]])$f([^-[:alnum:]]|\$)" >/dev/null <<<"$h" && continue
    [ "$f" = --archived ] || { echo "OpenCode $v lists no --standalone for opencode run: its runs would join the shared OpenCode service, whose config holds none of the guards, so it does not start"; return 1; }
    echo "OpenCode $v lists no --archived for opencode run, which every OpenCode 2.x run passes, so each would fail: install a later 2.x"; return 1
  done
  echo 2
}
# The --model (-m) of an OpenCode run (builder(), lib/session.sh; ocrun(), lib/review.sh): <provider>/<model>, then #<effort> when the seat has one other than "default".
ocmodel() { local e=${2:-}; [ "$e" != default ] || e=''; printf '%s\n' "${1#opencode:}${e:+#$e}"; } # <opencode:provider/model> [effort]
# The guard hook every Codex build, fix and rebase session runs (cxready(), README.md Codex builder).
# shellcheck disable=SC2034 # read by lib/session.sh, which conveyor.sh sources beside this file
CX_GUARD=${CONVEYOR_CODEX_GUARD:-$CODE/codex/guard.mjs}
# The guard hook every agy build, fix and rebase session runs (agyready(), lib/agy.sh).
# shellcheck disable=SC2034 # read by lib/agy.sh, which conveyor.sh sources beside this file
AGY_GUARD=${CONVEYOR_AGY_GUARD:-$CODE/agy/guard.mjs}
# shellcheck disable=SC2034 # read by lib/views.sh, lib/snapshot.sh and lib/control.sh, which conveyor.sh sources beside this file
MAX_REVIEWS=3 # the review rule in README.md: the review loop, the snapshot's facts and the card rows read rules.reviewsmax (reviewrules(), lib/control.sh), this only when that fails (reviewsnow(), snapfacts(), rows())
# The least time, in seconds, a `serve` run from its checkout runs before it restarts on the checkout's new engine code
# (turnopen(), lib/run.sh): it picks cards meanwhile, each on the checkout's new code (cardon(), lib/install.sh), so a
# belt that lands engine code every few minutes does not stop its picks to restart at each landing (issue 2213).
# CONVEYOR_RESTARTGAP sets another; a value that is not a whole number reads as the default.
# shellcheck disable=SC2034 # read by lib/run.sh, which conveyor.sh sources beside this file
RESTARTGAP=${CONVEYOR_RESTARTGAP:-600}; [[ $RESTARTGAP =~ ^[0-9]+$ ]] || RESTARTGAP=600
# shellcheck disable=SC2034 # read by lib/mainred.sh testroute(), which conveyor.sh sources beside this file
TESTFIXES=3   # the fix rounds a card's failing changed tests get before the card blocks (cardfailed(), lib/cardland.sh; issue 1695)
# shellcheck disable=SC2034 # read by lib/card.sh, which conveyor.sh sources beside this file
PRIVFIXES=3   # the fix rounds a privacy hit in a card's own change gets before the card is shut (afterreview(), lib/card.sh; issue 1670)
# The start of the reason of the block that shuts such a card (privshut(), lib/cardland.sh): needsask() (lib/needsask.sh),
# a job beside the card that can read the block before the shut, puts no such card to the owner.
# shellcheck disable=SC2034 # read by lib/cardland.sh and lib/needsask.sh, which conveyor.sh sources beside this file
PRIVSHUT="a privacy hit in the card's own change is still there"
# The reason of the blocked line, then of the closed line, of a card the owner stopped (shutopen(), lib/stuck.sh; shut(),
# lib/issues.sh). Here, not beside shut(): a read of the kept snapshot (recordsnow(), commands/snapshot.sh) loads no lib/issues.sh.
# shellcheck disable=SC2034 # read by lib/issues.sh, lib/partwait.sh, lib/views.sh, lib/needsask.sh, lib/stuck.sh and commands/snapshot.sh, among others
OWNSHUT='shut by the owner'
# The reason of the closed line of a card the engine shut (privshut(): shut() with engine, lib/issues.sh): read as
# OWNSHUT is (its issue still open, nothing landed), but it names no owner.
# shellcheck disable=SC2034 # read by lib/issues.sh, lib/views.sh, lib/snapshot.sh, lib/slices.sh, lib/testaction.sh and commands/shut.sh
ENGSHUT='shut by the engine'
# The reason of the closed line of a split part the owner dropped as moved out of its issue (`shut <card id> --moved`,
# partdone(), lib/partwait.sh): not built and not landed, but done for its umbrella (TADONE), so the parts that depend
# on it are picked; the umbrella's close comment names it as not built (gonein(), lib/dwgone.sh; umbrellas()).
# shellcheck disable=SC2034 # read by lib/partwait.sh, lib/slices.sh, lib/issues.sh and lib/snapshot.sh
MOVEDOUT='moved out of its issue by the owner: not built'
# How the reason of the closed line of a blocked main-red fix card starts when a push block gave its entry a new fix
# card (redswapped(), lib/redfix.sh): retry() (lib/issues.sh) names such a card replaced, not fixed, as main stays red.
# shellcheck disable=SC2034 # read by lib/redfix.sh and lib/issues.sh
SWAPPED='Replaced: the push block of '
# The end line of one card's lines (a jq def, cardend, on a json array), for retry() (lib/issues.sh) and healsharmstate()
# (lib/healsharmagain.sh): its last landed, closed or blocked line, so a later end line supersedes a blocked line; null if none.
# shellcheck disable=SC2034 # read by lib/issues.sh and lib/healsharmagain.sh
CARDEND='def cardend: map(select(.step | IN("landed", "closed", "blocked"))) | last;'
# A card record line (a jq filter, with $shut, $own and $eng the SHUT, OWNSHUT and ENGSHUT reasons) that ends a card whose work is on main: it
# landed, or it ended closed because main already did what it asks (closed(), lib/followups.sh: ALREADY-DONE), as umbrellas() reads
# an issue's slice; a split part closed as moved out (MOVEDOUT) ends so too, with no work on main. A card shut by hand is not one. A card or an issue that depends on it by its id, or an umbrella it is a part of,
# goes on from there (testpick(), upnext(), umbrellas()). Here, as every command loads this file: `pick --dry` loads no lib/testaction.sh.
# shellcheck disable=SC2034 # read by lib/testaction.sh, lib/pick.sh, lib/partwait.sh, lib/slices.sh, lib/dwgone.sh and lib/lane.sh
TADONE='(.step == "landed" or (.step == "closed" and ((.reason // "") | IN($shut, $own, $eng) | not)))'
# talanded($l; $off): of the card lines $l, the cards a TADONE line ends, by card, as an object (INDEX); a landed line
# whose commit is in $off (offlanded(), lib/lane.sh: a commit main does not hold, one a line) is no landing. The one
# filter of testpick() (lib/testaction.sh) and partfree() (lib/partwait.sh), which read <off> once for a pick.
# shellcheck disable=SC2034 # read by lib/testaction.sh and lib/partwait.sh
TALANDED='def talanded($l; $off): ($off | split("\n") | map(select(. != "")) | INDEX(.)) as $offc
  | $l | map(select('"$TADONE"' and ((.step == "landed" and $offc[(.sha | strings) // ""] != null) | not)) | .card) | INDEX(.);'
# taentlanded($l; $landed): the entries of the cards $landed (talanded()) holds, by the entry their picked line names.
# <dep> | tadeplanded($r; $landed; $entrylanded): whether the card a `Depends on:` line names (an entry's id, card or
# was in the record $r) is done: the card of its entry is in $landed; an id no entry names (an older engine trimmed a
# landed split part) is done when it or a card picked with it as its entry is. The one reading of a done dependency of
# testpick() (lib/testaction.sh) and umbrellaparts() (lib/testcardact.sh), so a release says what the pick does.
# shellcheck disable=SC2034 # read by lib/testaction.sh and lib/testcardact.sh
TADEPLANDED='def taentlanded($l; $landed): [$l[] | select(.step == "picked" and (.entry | type) == "string" and $landed[.card // ""] != null) | .entry] | INDEX(.);
  def tadeplanded($r; $landed; $entrylanded): . as $d | ((first($r[] | . as $e | select($d | IN($e.id, $e.card, ($e.was // [])[]))) | [.card // $d]) // null) as $k
    | if $k != null then $landed[$k[0]] != null else $landed[$d] != null or $entrylanded[$d] != null end;'
# The follow-up depth cap (fudepth(), lib/fufile.sh), MAX_DEPTH, the depth past which no follow-up is filed: the
# rule Follow-up depth, rules.followupdepth of the control record (a whole number from 1 to FUDEPTHMAX,
# `conveyor.sh control rules followupdepth=<n>`), 3 when the record has none or cannot be read. fudepthcap() sets
# MAX_DEPTH and FUCAP (FUCAPAT with the cap), the reason of a finding put on the self-heals list at the cap (capheals(),
# lib/fufile.sh). It runs here, and the loop runs it on the maintenance clock (turnask(), lib/run.sh), so a changed rule holds
# from the next filing after that. The readers of a chain already filed do not read the rule: a chain filed under a higher
# one stays that deep after the rule is lowered, so the pick's wait read (ups() of DEPS, lib/prompts.sh) reads the
# whole chain and inherit() (lib/prompts.sh) up to FUDEPTHMAX levels.
# shellcheck disable=SC2034 # read by inherit() (lib/prompts.sh)
FUDEPTHMAX=5
FUCAPAT='its issue is a follow-up at the depth cap of %s, so no deeper follow-up is filed'
fudepthcap() {
  local d
  d=$(jq -r '.rules.followupdepth // 3 | numbers' "$CONTROL" 2>/dev/null) && [[ $d =~ ^[1-5]$ ]] || d=3 # a value ctlcheck() refuses (a text, 0, 6, 2.5) is 3 too
  # shellcheck disable=SC2034 # read by lib/card.sh, lib/cardland.sh, lib/followups.sh and commands/retry.sh
  MAX_DEPTH=$d
  # shellcheck disable=SC2059,SC2034 # FUCAPAT is the format; FUCAP is read by lib/followups.sh and lib/heals.sh
  printf -v FUCAP "$FUCAPAT" "$d"
}
fudepthcap
