# SPDX-License-Identifier: Apache-2.0
# Whether the privacy check runs: the repository's visibility on GitHub (privmode()), the one reader of it. The pack's
# privacy.mode is not read: a pack that still has it is no error. Sourced by lib/issues.sh.
PRIVVIS_MAX=3600 # seconds a kept visibility is used before GitHub is asked again

# The repository of the pack's remote: GitHub's <owner>/<name> when its URL names one there, else the URL as git gives
# it, else the remote's name. The remote is REMOTE (names()), read from the pack when a command has not set it (doctor).
privrepo() {
  local u m=${REMOTE:-}
  [ -n "$m" ] || packget remote m || m=''
  u=$(git -C "$MAIN" remote get-url "$m" 2>/dev/null) || u=$m
  u=${u%/}; u=${u%.git}
  [[ ! $u =~ ^(https://([^/@]+@)?github\.com/|ssh://git@github\.com/|git@github\.com:)([A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+)$ ]] || u=${BASH_REMATCH[3]}
  printf '%s\n' "$u"
}
# Prints public or private, from `gh repo view <repo> --json visibility` (PUBLIC: public; PRIVATE or INTERNAL:
# private), kept in PRIVVIS as {repo, visibility, at}. A kept row of this repository no older than PRIVVIS_MAX seconds
# is used with no gh call; a row of another repository is not used. When gh fails, or gives another answer, the kept
# row is used whatever its age; with none, it prints public (a leak from a public repository is the worse error) and
# logs one line on the engine's own stderr (LOGFD) that says so. A kept file that is not one such object counts as no
# row. Never fails. With fresh, GitHub's answer alone: no kept row is used, of any age, and when gh fails it prints
# public (release's read before its push: a private answer that GitHub did not give then would publish unchecked text).
privmode() { # [fresh]
  local r k v
  r=$(privrepo)
  if [ "${1:-}" = fresh ]; then k=fresh-only; else k=$(jq -rs --arg r "$r" --argjson m "$PRIVVIS_MAX" '(($ENV.CONVEYOR_NOW // "" | tonumber?) // now) as $n
    | if length == 1 and (.[0] | type == "object" and (keys == ["at", "repo", "visibility"]) and (.repo | type == "string")
        and (.visibility | IN("public", "private")) and (.at | type == "string" and test("^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$")))
      then .[0] | if .repo != $r then "none" elif ($n - (.at | fromdateiso8601)) as $a | $a >= 0 and $a <= $m
        then "fresh \(.visibility)" else "stale \(.visibility)" end
      else "bad" end' "$PRIVVIS" 2>/dev/null) || k=bad
  [ -e "$PRIVVIS" ] || k=none; fi
  [ "${k%% *}" != fresh ] || { printf '%s\n' "${k#* }"; return 0; }
  v=''; [ -z "$r" ] || v=$(timeout 30 gh repo view "$r" --json visibility 2>/dev/null < /dev/null | jq -r '.visibility | strings' 2>/dev/null)
  case $v in PUBLIC) v=public ;; PRIVATE | INTERNAL) v=private ;; *) v='' ;; esac
  if [ -n "$v" ]; then
    jq -cn --arg r "$r" --arg v "$v" '{repo: $r, visibility: $v, at: ((($ENV.CONVEYOR_NOW // "" | tonumber?) // now) | floor | todate)}' \
      > "$PRIVVIS.$BASHPID" 2>/dev/null && mv -f "$PRIVVIS.$BASHPID" "$PRIVVIS" 2>/dev/null || rm -f "$PRIVVIS.$BASHPID"
    printf '%s\n' "$v"; return 0
  fi
  [ "${k%% *}" != stale ] || { printf '%s\n' "${k#* }"; return 0; }
  [ "$k" != bad ] || k=" ($PRIVVIS is not one {repo, visibility, at} object)"
  if [ "$k" = fresh-only ]; then k='a kept one is not used here'; else k="none is kept${k#none}"; fi
  echo "conveyor: privacy: the repository's visibility on GitHub could not be read (gh repo view ${r:-<no remote>}) and $k, so it counts as public" >&"${LOGFD:-2}"
  echo public
}
