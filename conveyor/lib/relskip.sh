# SPDX-License-Identifier: Apache-2.0
# `conveyor.sh release-run skip <version> --by <who>` (issue 2070): the owner's release of <version> with no suite run, remote CI checks or deployment test (reldeploy(), lib/reldeploy.sh).
# It refuses, and changes nothing, when there are no release notes of <version> (relnonotes(): none in the state folder,
# and none on $REMOTE/$BRANCH) or the tag v<version> exists. release writes the notes into its release commit, as below.
# Then it stops the release run of <version> under way, or the one that waits, as `release-run stop <version>` does
# (releasestop(), lib/fulltest.sh), and runs release (commands/release-prep.sh) here, which the caller has given
# RELSKIP=1 and RELBY=<who>: no suite runs, and the remote CI checks and the deployment test are bypassed; every other check of release, its lock, hold and pause (rellock(),
# relhold()), stays as it is. The GitHub release's body is the notes alone, and the run's record gets
# skipped: {by, at, ci: true}.
# Sourced by commands/release-prep.sh.
# Two of release's refusals, which release() reads, and relskip() too before it stops a run: each prints its reason and
# succeeds when it refuses.
reltagged() { git rev-parse -q --verify "refs/tags/v$1" > /dev/null && echo "the tag v$1 already exists"; } # <version>
# The release notes of <version> that release-prep drafts and `release` writes into its release commit as
# docs/releases/<version>.md: one file in the state folder.
relnotesfile() { printf '%s\n' "${STATE%/*}/release/$1.md"; } # <version>
# No notes to release: none saved in relnotesfile(), and none on <commit> (docs/releases/<version>.md committed by hand).
relnonotes() { # <version> <commit> <the commit's name in the reason>
  local f; f=$(relnotesfile "$1")
  [ -z "$(tr -d '[:space:]' 2>/dev/null < "$f")" ] && [ -z "$(git show "$2:docs/releases/$1.md" 2>/dev/null | tr -d '[:space:]')" ] \
    && echo "there are no release notes: $f is missing or empty, and docs/releases/$1.md is not on $3: run release-prep $1, which drafts them there"
}
relskip() { # <version>
  local out rc
  git fetch -q "$REMOTE" "+refs/heads/$BRANCH:refs/remotes/$REMOTE/$BRANCH" 'refs/tags/v*:refs/tags/v*' < /dev/null \
    || { echo "conveyor: release-run: refused, nothing stopped, tagged or released: $REMOTE/$BRANCH could not be read" >&2; return 1; }
  # release's own checks (above), its notes read on $REMOTE/$BRANCH.
  ! { out=$(reltagged "$1") || out=$(relnonotes "$1" "refs/remotes/$REMOTE/$BRANCH" "$REMOTE/$BRANCH"); } || { echo "conveyor: release-run: refused, nothing stopped, tagged or released: $out" >&2; return 1; }
  # 2: no run is under way and none waits, so there is nothing to stop. 3: stopped, but its deployment test can go on on
  # GitHub, which this release does not wait for.
  out=$(releasestop "$1" 2>&1); rc=$?
  if [ $rc = 0 ]; then printf '%s\n' "$out"
  elif [ $rc = 3 ]; then printf '%s\n' "$out" >&2
  elif [ $rc != 2 ]; then printf '%s\n' "$out" >&2; echo "conveyor: release-run: refused, nothing tagged or released: the release run under way is not stopped" >&2; return 1; fi
  relrun release "$1"
}
# The caller of release-run skip can end before the release does (for example, an ssh session or a shell stopped before
# the release ends), and a release in that shell's process group ended with it before writing its end, so its record
# said it was lost (issue 2977). So the release runs in a session of its own (p_execsid, lib/portable.sh), reading
# nothing, as releasego()'s run does, through a second call of release-run skip marked CONVEYOR_RELSKIP_RUN. Its stdout
# and stderr go to out and err in a folder of its own under $CARDS/release, and its exit, once it ends, to that
# folder's FIFO end; it holds none of the caller's output, as ssh and a command substitution wait until every holder of
# it has closed it. By default this shell waits until the detached release finishes, and Foreman's `ask` runs
# `release-run skip` with no time limit (pylib/foreman/main.py, actions.py), so Foreman `ask` and direct shells get the
# tag address or refusal even for a multi-minute release. Callers with a short HTTP timeout (the Board and `/pulse`)
# set CONVEYOR_RELSKIP_WAIT to bound the wait:
# - the run ended: its stdout, then its stderr (the release line, or the refusal and its reason), are printed, the
#   folder is removed, and this shell ends as the run ended;
# - still running when CONVEYOR_RELSKIP_WAIT runs out: one line says the release is running and names the folder, and
#   this shell ends 0. The run goes on to its end, writes it in its record, and leaves its output in that folder.
# A caller that ends first gets nothing printed, and the run goes on as above.
relskipgo() { # <release-run's arguments: skip <version> --by <who> ...>
  local d
  relwaitfifo skip || return 1
  d=$RELWAITDIR
  ( exec {RELWAITFD}<&- 8>&-
    ( CONVEYOR_RELSKIP_RUN=1 CONVEYOR_MAIN=$MAIN CONVEYOR_CARDS=$CARDS p_execsid bash "$HERE/conveyor.sh" release-run "$@" ) > "$d/out" 2> "$d/err"
    echo $? 1<> "$d/end" ) < /dev/null > /dev/null 2>&1 & # 1<>: opened read-write, so a FIFO this shell no longer reads does not block it
  if relwaitend; then
    cat "$d/out"; cat "$d/err" >&2; rm -rf "$d"
    return "$RELWAITRC"
  fi
  echo "conveyor: release-run: release $2 is running without the test suite, remote CI checks or the deployment test, by $4; its output is in $d (out and err), and its end shows in foreman status"
}
# The wait of a detached release run, shared by relskipgo() (above) and releasego() (commands/release-prep.sh).
# relwaitfifo <name> [default wait seconds]: RELWAITDIR, a new folder <name>.XXXXXX under $CARDS/release holding the
# FIFO end, open read-write on descriptor RELWAITFD (a run's child closes it), and RELWAITSEC: CONVEYOR_RELSKIP_WAIT
# when set, else <default wait seconds> (empty: wait until the run ends). Fails, with why on stderr and nothing left
# made, when a set wait is no whole number over 0 or the folder or FIFO cannot be made. The run writes its exit status
# to the end, with 1<> so it never blocks when no one reads.
relwaitfifo() { # <name> [default wait seconds]
  local d='' w=${2:-}
  if [ -n "${CONVEYOR_RELSKIP_WAIT+x}" ]; then w=$CONVEYOR_RELSKIP_WAIT; fi
  RELWAITDIR='' RELWAITSEC=$w
  [ -z "$w" ] && [ -z "${CONVEYOR_RELSKIP_WAIT+x}" ] || [[ $w =~ ^[1-9][0-9]*$ ]] \
    || { echo "conveyor: release-run: CONVEYOR_RELSKIP_WAIT $w is not a whole number of seconds over 0; nothing run" >&2; return 1; }
  d=$(mktemp -d "$CARDS/release/$1.XXXXXX") && mkfifo "$d/end" && exec {RELWAITFD}<> "$d/end" \
    || { [ -z "$d" ] || rm -rf "$d"; echo "conveyor: release-run: no scratch folder in $CARDS/release; nothing run" >&2; return 1; }
  RELWAITDIR=$d
}
# relwaitend: the run's exit status in RELWAITRC once it wrote it to the end (within RELWAITSEC seconds when set, else
# until the run ends); fails when the wait runs out first. Either way RELWAITFD is closed.
relwaitend() {
  RELWAITRC=''
  if [ -n "$RELWAITSEC" ]; then
    if read -r -t "$RELWAITSEC" -u "$RELWAITFD" RELWAITRC; then exec {RELWAITFD}<&-; return 0; fi
  elif read -r -u "$RELWAITFD" RELWAITRC; then exec {RELWAITFD}<&-; return 0; fi
  exec {RELWAITFD}<&-; return 1
}
