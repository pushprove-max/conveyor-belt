# SPDX-License-Identifier: Apache-2.0
declare -F gh_run >/dev/null 2>&1 || . "${BASH_SOURCE[0]%/*}/tracker.sh" || return 1 # gh_run()
# Whether the privacy check runs: the repository's visibility on GitHub (privmode()), the one reader of it. The pack's
# privacy.mode is not read: a pack that still has it is no error. Sourced by lib/issues.sh.
. "${BASH_SOURCE[0]%/*}/ghremote.sh" || return 1 # ghpackhost(), ghurlhost(), ghslug(): privrepo() and privhere()
PRIVVIS_MAX=3600    # seconds a kept visibility is used before GitHub is asked again
PRIVVIS_TIMEOUT=30  # total seconds privmode() may spend (lock wait plus its own gh ask), leaving gh_write's 60 s inside the Board's 90 s GH_LIMIT
PRIVVIS_WAIT=5      # seconds privmode() waits for another caller's ask (its lock) before it asks GitHub itself

# The repository of the pack's remote: <owner>/<name> when its URL matches the pack's configured GitHub host
# (ghpackhost(): tracker.host when tracker.type is unset or github, else github.com), else the URL as git gives it,
# else the remote's name. The remote is REMOTE (names()), read from the pack when a command has not set it (doctor).
privrepo() {
  local u m=${REMOTE:-} h=''
  [ -n "$m" ] || packget remote m || m=''
  u=$(git -C "$MAIN" remote get-url "$m" 2>/dev/null) || u=$m
  if ghpackhost h && [ "$(ghurlhost "$u" "$h" 2>/dev/null)" = "$h" ]; then
    ghslug "$u" "$h" && return 0
  fi
  u=${u%/}; printf '%s\n' "${u%.git}"
}
# The gh switches (options with no value) that leave a write's host and repository as they are: privhere() reads a
# write with any option not in GHVALUE (pylib/tracker/writegate.py), ghvalue() (lib/issues.sh), the file options or this list as one that may go
# elsewhere (--hostname), and gh_write checks its text as a public repository's.
GHSWITCH='--merge --squash --rebase --delete-branch --admin --auto --disable-auto --draft --verify-tag --prerelease
  --latest --generate-notes --paginate --silent --include --verbose --approve --request-changes --comment --fill --force
  --yes --confirm -a -c -d -i -m -r -s -y'
GHSWITCH=${GHSWITCH//$'\n'/ }
# Whether a gh write (gh_write(), lib/issues.sh) surely goes to the pack remote's repository (privrepo()), on the
# pack's configured GitHub host (ghpackhost(): tracker.host, defaulting to github.com; never GH_HOST). An allowlist of
# each part of the target: it holds only when ghpackhost() succeeds and GH_HOST is unset or matches that host
# (case-insensitively); when the pack remote is a URL (scheme:// or user@host:), its host matches that host; each option
# is one whose name gh_write knows (a value option of the command, ghvalue(); a file option; a switch of GHSWITCH) and
# none other (--hostname, or any that may send the write to another host or repository); the repository its --repo or
# -R value <repo> names (- when none is given: then GH_REPO's, as gh reads it, or the pack remote's) is the pack
# remote's; api's endpoint in <command> (gh_cmd(), pylib/tracker/writegate.py) is repos/<owner>/<name>/... (repos/{owner}/{repo}/... keeps that
# target); and no argument is a whole URL (<scheme>://, no space) but one of https://<pack host>/<the pack remote>/. A
# group of short options is read letter by letter until a value option (or F) takes the rest. It fails for any other
# shape (another host, another repository, its URL, an api endpoint that names no repository such as graphql, an option
# it does not know, an invalid tracker.host or non-GitHub tracker.type): gh_write then checks the text as a public
# repository's. Bug: from a private project, a write to a public repository posted its text unchecked.
privhere() { # <repo> <command> <gh arguments>
  local t=$1 c=$2 a p h gh u m=${REMOTE:-} i k val ended='' skip=''; shift 2
  ghpackhost h || return 1
  gh=${GH_HOST:-$h}; gh=${gh,,}
  [ "$gh" = "$h" ] || return 1
  [ -n "$m" ] || packget remote m || m=''
  u=$(git -C "$MAIN" remote get-url "$m" 2>/dev/null) || u=$m
  # A URL-shaped pack remote (scheme:// or SCP user@host:) must match the pack's configured GitHub host.
  if [ -n "$u" ] && [[ $u =~ ^[[:alpha:]][[:alnum:]+.-]*://[^[:space:]]*$ || $u =~ ^[^/[:space:]]+@[^:/[:space:]]+: ]]; then
    [ "$(ghurlhost "$u" "$h" 2>/dev/null)" = "$h" ] || return 1
  fi
  p=$(privrepo); [ "$t" != - ] || t=${GH_REPO:--}
  if [[ $c == "api "* ]]; then
    [[ ${c#api } =~ ^/?repos/([^/]+/[^/]+)(/|$) ]] || return 1
    [ "${BASH_REMATCH[1]}" = '{owner}/{repo}' ] || t=${BASH_REMATCH[1]}
  fi
  val="$(ghvalue "$@") -F --field --body-file --input --notes-file "
  # skip: the argument after a value option given without its value (--body <x>, -cb <x>) is that value, as gh reads it,
  # never an option or the end of options. Bug: `--body -- --hostname=<host>` ended the check at the value --.
  for a; do
    if [ -z "$ended$skip" ] && [ "$a" = -- ]; then ended=1
    elif [ -z "$ended$skip" ] && [[ $a == --?* ]]; then [[ "$val $GHSWITCH " == *" ${a%%=*} "* ]] || return 1
      [[ $a == *=* || $val != *" $a "* ]] || skip=1
    elif [ -z "$ended$skip" ] && [[ $a =~ ^-[[:alpha:]] ]]; then
      for ((i = 1; i < ${#a}; i++)); do
        k=-${a:i:1}; [[ $k == -[[:alpha:]] ]] || break
        [[ $val == *" $k "* ]] && { [ $((i + 1)) != ${#a} ] || skip=1; break; }; [[ " $GHSWITCH " == *" $k "* ]] || return 1
      done
    else skip=''; [[ ! $a =~ ^[[:alpha:]][[:alnum:]+.-]*://[^[:space:]]*$ ]] || { [ -n "$p" ] && [[ $a == "https://$h/$p/"* ]]; } || return 1; fi
  done
  [ "$t" = - ] || [ "$t" = "$p" ]
}
# Prints public or private, from `gh repo view <repo> --json visibility` (PUBLIC: public; PRIVATE or INTERNAL:
# private), kept in PRIVVIS as {repo, visibility, at}. A kept row of this repository no older than PRIVVIS_MAX seconds
# is used with no gh call; a row of another repository is not used. When gh fails, or gives another answer, the kept
# row is used whatever its age; with none, it prints public (a leak from a public repository is the worse error) and
# logs one line on the engine's own stderr (LOGFD) that says so. A kept file that is not one such object counts as no
# row. Never fails. With fresh, GitHub's answer alone: no kept row is used, of any age, and when gh fails it prints
# public (the read before a push of release and of a card's GitHub check, cc_privacy_check(): a private answer that GitHub
# did not give then would publish unchecked text).
# The read, the ask and the write hold the lock <PRIVVIS>.lock, so a second caller (gh-write in another process) waits
# and reads the row the first one wrote, with no second gh call; a lock that cannot be taken is no error. Bug: both
# callers read an old row before either wrote, and both asked GitHub. A caller waits at most PRIVVIS_WAIT seconds for
# the lock, then spends at most the remainder of PRIVVIS_TIMEOUT seconds on its own gh ask (none if none is left), so
# privmode() and gh_write()'s 60 s gh call stay within the Board's 90 s GH_LIMIT. Bug: callers waited in a line, and
# then a 30 s lock wait plus a 30 s gh timeout pushed a slow GitHub write past GH_LIMIT.
privmode() { # [fresh]
  local lock='' start=$SECONDS wait=$PRIVVIS_WAIT rem
  [ "$wait" -le "$PRIVVIS_TIMEOUT" ] || wait=$PRIVVIS_TIMEOUT
  { exec {lock}>>"$PRIVVIS.lock"; } 2>/dev/null && flock -w "$wait" "$lock" 2>/dev/null || :
  rem=$((PRIVVIS_TIMEOUT - (SECONDS - start)))
  privmodeheld "$rem" "$@"
  [ -z "$lock" ] || exec {lock}>&-
}
privmodeheld() { # <remaining seconds> [fresh]: privmode(), under its lock
  local rem=$1 r k v h=''; shift
  r=$(privrepo)
  # privrepo() names a repository on the pack's host. Bug: gh asked GH_HOST's host for it, and a private repository of the
  # same name there made a public one count as private.
  if ghpackhost h; then local -x GH_HOST=$h; fi
  if [ "${1:-}" = fresh ]; then k=fresh-only; else k=$(jq -rs --arg r "$r" --argjson m "$PRIVVIS_MAX" '(($ENV.CONVEYOR_NOW // "" | tonumber?) // now) as $n
    | if length == 1 and (.[0] | type == "object" and (keys == ["at", "repo", "visibility"]) and (.repo | type == "string")
        and (.visibility | IN("public", "private")) and (.at | type == "string" and test("^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$")))
      then .[0] | if .repo != $r then "none" elif ($n - (.at | fromdateiso8601)) as $a | $a >= 0 and $a <= $m
        then "fresh \(.visibility)" else "stale \(.visibility)" end
      else "bad" end' "$PRIVVIS" 2>/dev/null) || k=bad
  [ -e "$PRIVVIS" ] || k=none; fi
  [ "${k%% *}" != fresh ] || { printf '%s\n' "${k#* }"; return 0; }
  v=''; [ -z "$r" ] || [ "$rem" -le 0 ] || v=$(gh_run --timeout "$rem" repo view "$r" --json visibility 2>/dev/null < /dev/null | jq -r '.visibility | strings' 2>/dev/null)
  case $v in PUBLIC) v=public ;; PRIVATE | INTERNAL) v=private ;; *) v='' ;; esac
  if [ -n "$v" ]; then
    # A caller can outwait the lock. Keep live writes outside the old numeric names.
    local tmp=$PRIVVIS.tmp.$BASHPID
    if jq -cn --arg r "$r" --arg v "$v" '{repo: $r, visibility: $v, at: ((($ENV.CONVEYOR_NOW // "" | tonumber?) // now) | floor | todate)}' \
      > "$tmp" && mv -f "$tmp" "$PRIVVIS"; then
      if [ ! -s "$PRIVVIS.lock" ]; then
        find -H "${PRIVVIS%/*}" -maxdepth 1 -type f -name "${PRIVVIS##*/}.[0-9]*" ! -name "${PRIVVIS##*/}.*[!0-9]*" -exec rm -f {} + \
          && echo cleaned >> "$PRIVVIS.lock"
      fi
    else
      rm -f "$tmp"
    fi
    printf '%s\n' "$v"; return 0
  fi
  [ "${k%% *}" != stale ] || { printf '%s\n' "${k#* }"; return 0; }
  [ "$k" != bad ] || k=" ($PRIVVIS is not one {repo, visibility, at} object)"
  if [ "$k" = fresh-only ]; then k='a kept one is not used here'; else k="none is kept${k#none}"; fi
  echo "conveyor: privacy: the repository's visibility on GitHub could not be read (gh repo view ${r:-<no remote>}) and $k, so it counts as public" >&"${LOGFD:-2}"
  echo public
}
